"""
Citizen Profile and User Identity Service for SchemeSathi.

Manages:
- MongoDB `users` collection linked to Clerk User IDs.
- MongoDB `citizen_profiles` collection linked 1-to-1 to Clerk identity.
- Profile completion calculation.
- Auto-migration from legacy `form_submissions` records when a Clerk user logs in.
"""

from __future__ import annotations

import math
import os
import re
from datetime import datetime, timezone
from typing import Any, Dict, List, Optional, Tuple, Union
from pydantic import BaseModel, Field, field_validator
from pymongo import ASCENDING, ReturnDocument

from eligibility.eligibility_engine import CitizenProfile

# --------------------------------------------------------------------------- #
# Mongo Connection Setup
# --------------------------------------------------------------------------- #
from database import db

users_collection = db["users"]
profiles_collection = db["citizen_profiles"]
from form import collection as legacy_form_collection, FormData

# Ensure unique indexes
try:
    users_collection.create_index([("clerk_user_id", ASCENDING)], unique=True, name="uniq_clerk_user_id")
    users_collection.create_index([("email", ASCENDING)], name="idx_users_email")
    profiles_collection.create_index([("clerk_user_id", ASCENDING)], unique=True, name="uniq_profile_clerk_id")
    profiles_collection.create_index([("email", ASCENDING)], name="idx_profile_email")
except Exception:
    pass


# --------------------------------------------------------------------------- #
# Models
# --------------------------------------------------------------------------- #
class UserSyncPayload(BaseModel):
    clerk_user_id: str = Field(max_length=150, description="Unique Clerk user ID, e.g. user_2nK...")
    email: Optional[str] = Field(default=None, max_length=254)
    full_name: Optional[str] = Field(default=None, max_length=150)
    avatar_url: Optional[str] = Field(default=None, max_length=2048)
    provider: Optional[str] = Field(default="google", max_length=40)


class CitizenProfileUpdatePayload(BaseModel):
    clerk_user_id: Optional[str] = None
    email: Optional[str] = None

    # Step 1: Personal
    full_name: Optional[str] = None
    dob: Optional[str] = None
    gender: Optional[str] = None
    marital_status: Optional[str] = None

    # Step 2: Residence
    state: Optional[str] = None
    district: Optional[str] = None
    tehsil: Optional[str] = None
    area_type: Optional[str] = None  # rural / urban
    domicile_status: Optional[str] = None  # yes / in_progress / no
    local_residence_outside: Optional[bool] = None
    family_id: Optional[str] = None

    # Step 3: Occupation & Education
    occupation: Optional[str] = None
    study_level: Optional[str] = None
    education_course: Optional[str] = None
    institution_type: Optional[str] = None
    school_or_college_name: Optional[str] = None

    # Step 4: Special Eligibility
    social_category: Optional[str] = None  # General / OBC / SC / ST / EWS
    caste_certificate_status: Optional[str] = None
    community: Optional[str] = None
    pwd_status: Optional[Union[bool, str]] = None
    disability_percentage: Optional[float] = Field(None, ge=0, le=100)
    minority_status: Optional[Union[bool, str]] = None
    income_certificate_status: Optional[str] = None
    annual_income: Optional[Union[float, int, str]] = None

    # Step 5: Documents & Custom Scheme Answers
    documents: Optional[List[str]] = None
    scheme_answers: Optional[Dict[str, Any]] = None

    household_size: Optional[int] = Field(None, ge=1)
    draft: Optional[FormData] = None
    saved_schemes: Optional[List[str]] = Field(None, max_length=500)
    recorded_status: Optional[Dict[str, str]] = None
    reminders_enabled: Optional[bool] = None
    reminder_dates: Optional[Dict[str, str]] = None
    notifications_read_at: Optional[datetime] = None

    # App Preferences
    language: Optional[str] = None

    @field_validator("annual_income", "disability_percentage", "household_size", mode="before")
    @classmethod
    def _reject_bool_numerics(cls, value):
        if isinstance(value, bool):
            raise ValueError("Boolean is not valid for numeric profile fields")
        return value

    @field_validator("annual_income", mode="before")
    @classmethod
    def _validate_income_boundary(cls, value):
        if value is None or isinstance(value, bool):
            return value
        if isinstance(value, (int, float)):
            if not math.isfinite(float(value)) or float(value) < 0:
                raise ValueError("annual_income must be a finite non-negative number")
            return value
        if isinstance(value, str):
            raw = value.strip()
            if not raw:
                return raw
            lowered = raw.casefold()
            if re.fullmatch(r"-\s*[\d,\.]+(?:\s*(?:lakh|lac|l|crore|cr))?", lowered):
                raise ValueError("annual_income cannot be negative")
            # Reject malformed purely-numeric comma groupings like '1,2,3'
            if re.fullmatch(r"(?:₹|rs\.?\s*)?\s*[\d,]+(?:\.\d+)?", lowered):
                cleaned_num = re.sub(r"^(?:₹|rs\.?\s*)\s*", "", lowered)
                if "," in cleaned_num and not (
                    re.fullmatch(r"\d{1,3}(?:,\d{3})+(?:\.\d+)?", cleaned_num)
                    or re.fullmatch(r"\d{1,2}(?:,\d{2})*,\d{3}(?:\.\d+)?", cleaned_num)
                ):
                    raise ValueError("Malformed income number grouping")
        return value


# Core evaluation fields used to calculate profile completeness
CORE_FIELDS = [
    "full_name",
    "dob",
    "gender",
    "state",
    "district",
    "occupation",
    "annual_income",
    "social_category",
]


def calculate_profile_completion(data: Dict[str, Any]) -> Tuple[int, List[str]]:
    """Calculates profile completion percentage and returns list of missing essential fields."""
    missing: List[str] = []
    filled = 0
    for f in CORE_FIELDS:
        val = data.get(f)
        if val is not None and str(val).strip():
            filled += 1
        else:
            missing.append(f)

    # Base percentage from 8 core fields (up to 80%)
    base_score = int((filled / len(CORE_FIELDS)) * 80)

    # Additional 20% for education/institution and documents
    bonus = 0
    if data.get("education_course") or data.get("study_level"):
        bonus += 10
    if data.get("documents") and len(data["documents"]) > 0:
        bonus += 10

    total_pct = min(100, base_score + bonus)
    return total_pct, missing


# --------------------------------------------------------------------------- #
# User & Profile Services
# --------------------------------------------------------------------------- #
class UserProfileService:
    @classmethod
    def sync_clerk_user(cls, payload: UserSyncPayload) -> Dict[str, Any]:
        """
        Syncs authenticated Clerk user to the `users` collection.
        If a citizen profile does not exist yet:
          1) Checks legacy `form_submissions` by email to migrate existing profile data.
          2) Creates new `citizen_profiles` document.
        """
        now = datetime.now(timezone.utc)
        clean_email = (payload.email or "").strip().lower() or None

        # 1. Upsert users collection
        user_doc = {
            "clerk_user_id": payload.clerk_user_id,
            "email": clean_email,
            "full_name": payload.full_name,
            "avatar_url": payload.avatar_url,
            "provider": payload.provider or "google",
            "last_sign_in_at": now,
            "updated_at": now,
        }

        users_collection.update_one(
            {"clerk_user_id": payload.clerk_user_id},
            {
                "$set": user_doc,
                "$setOnInsert": {"created_at": now},
            },
            upsert=True,
        )

        # 2. Check or create citizen profile
        profile = profiles_collection.find_one({"clerk_user_id": payload.clerk_user_id})
        if not profile and clean_email:
            # Also check if existing profile was created with this email
            profile = profiles_collection.find_one({"email": clean_email, "clerk_user_id": None})
            if profile:
                # Link existing profile with this clerk_user_id
                linked = profiles_collection.update_one(
                    {"_id": profile["_id"], "clerk_user_id": None},
                    {"$set": {"clerk_user_id": payload.clerk_user_id, "updated_at": now}},
                )

                if not linked.matched_count:
                    profile = None

        if not profile:
            # Check for legacy submission by email to migrate
            legacy_doc = legacy_form_collection.find_one(
                {"email": clean_email, "clerk_user_id": None},
                sort=[("created_at", -1)],
            ) if clean_email else None

            new_profile: Dict[str, Any] = {
                "clerk_user_id": payload.clerk_user_id,
                "email": clean_email,
                "full_name": payload.full_name or (legacy_doc.get("full_name") if legacy_doc else None),
                "created_at": now,
                "updated_at": now,
                "documents": [],
                "scheme_answers": {},
            }

            if legacy_doc:
                # Migrate fields from legacy form submission
                migrate_keys = [
                    "dob", "gender", "marital_status", "state", "district", "tehsil",
                    "area_type", "domicile_status", "local_residence_outside", "family_id",
                    "occupation", "study_level", "education_course", "institution_type",
                    "school_or_college_name", "social_category", "caste_certificate_status",
                    "pwd_status", "minority_status", "income_certificate_status", "annual_income",
                    "documents",
                ]
                for k in migrate_keys:
                    if legacy_doc.get(k) is not None:
                        new_profile[k] = legacy_doc.get(k)

            pct, missing = calculate_profile_completion(new_profile)
            new_profile["profile_completion_percentage"] = pct
            new_profile["missing_core_fields"] = missing

            profiles_collection.update_one(
                {"clerk_user_id": payload.clerk_user_id},
                {"$setOnInsert": new_profile},
                upsert=True,
            )
            profile = profiles_collection.find_one({"clerk_user_id": payload.clerk_user_id})

        # Return combined status
        profile_data = cls.sanitize_for_consent(dict(profile))
        if "_id" in profile_data:
            profile_data["_id"] = str(profile_data["_id"])

        pct, missing = calculate_profile_completion(profile_data)
        # Check if citizen has filled the form beyond default sign-in fields
        has_filled_form = bool(
            profile_data.get("dob")
            and profile_data.get("state")
            and profile_data.get("district")
        )
        return {
            "status": "success",
            "clerk_user_id": payload.clerk_user_id,
            "email": clean_email,
            "profile_exists": True,
            "has_completed_form": has_filled_form,
            "profile_completion_percentage": pct,
            "missing_core_fields": missing,
            "profile": profile_data,
        }

    @classmethod
    def get_profile(
        cls, clerk_user_id: Optional[str] = None, email: Optional[str] = None
    ) -> Optional[Dict[str, Any]]:
        """Retrieve citizen profile by clerk_user_id or email."""
        query = {}
        if clerk_user_id and clerk_user_id.strip():
            query["clerk_user_id"] = clerk_user_id.strip()
        elif email and email.strip():
            query["email"] = email.strip().lower()
        else:
            return None

        doc = profiles_collection.find_one(query)
        if not doc and email and not clerk_user_id:
            # Fallback to legacy form collection
            legacy = legacy_form_collection.find_one({"email": email.strip().lower()}, sort=[("created_at", -1)])
            if legacy:
                doc = legacy

        if not doc:
            return None

        data = cls.sanitize_for_consent(dict(doc))
        if "_id" in data:
            data["_id"] = str(data["_id"])

        pct, missing = calculate_profile_completion(data)
        data["profile_completion_percentage"] = pct
        data["missing_core_fields"] = missing
        return data

    _SENSITIVE_PROFILE_FIELDS = (
        "social_category",
        "caste_certificate_status",
        "community",
        "pwd_status",
        "disability_percentage",
        "minority_status",
        "income_certificate_status",
    )
    _SENSITIVE_ANSWER_RE = re.compile(
        r"(social_category|caste_certificate|community|pwd|disability|minority|income_certificate)",
        re.I,
    )

    @classmethod
    def sanitize_for_consent(cls, profile_dict: Dict[str, Any]) -> Dict[str, Any]:
        """Strip retained sensitive answers whenever profile:sensitive_consent is explicitly False."""
        if not isinstance(profile_dict, dict):
            return {}
        data = dict(profile_dict)
        answers = dict(data.get("scheme_answers") or {})
        draft = dict(data.get("draft") or {}) if isinstance(data.get("draft"), dict) else None
        consent_withdrawn = answers.get("profile:sensitive_consent") is False
        if not consent_withdrawn:
            return data
        for f in cls._SENSITIVE_PROFILE_FIELDS:
            data.pop(f, None)
            if draft is not None:
                draft.pop(f, None)
        for k in list(answers):
            if k != "profile:sensitive_consent" and cls._SENSITIVE_ANSWER_RE.search(k):
                answers.pop(k, None)
        data["scheme_answers"] = answers
        if draft is not None:
            data["draft"] = draft
        return data

    @classmethod
    def update_profile(cls, payload: CitizenProfileUpdatePayload) -> Dict[str, Any]:
        """Update or create citizen profile in the `citizen_profiles` collection."""
        now = datetime.now(timezone.utc)
        query = {}
        if payload.clerk_user_id and payload.clerk_user_id.strip():
            query["clerk_user_id"] = payload.clerk_user_id.strip()
        elif payload.email and payload.email.strip():
            query["email"] = payload.email.strip().lower()
        else:
            raise ValueError("Either clerk_user_id or email must be provided to update profile.")

        update_dict = payload.model_dump(exclude_none=True)
        for field in ("scheme_answers", "recorded_status", "reminder_dates"):
            values = update_dict.get(field, {})
            if len(values) > 500 or any(not k or "." in k or "$" in k or len(k) > 256
                    or isinstance(v, (list, dict)) or len(str(v)) > 500 for k, v in values.items()):
                raise ValueError("Invalid profile answers")
        from datetime import date
        for day in update_dict.get("reminder_dates", {}).values():
            date.fromisoformat(day)
        if "notifications_read_at" in update_dict:
            update_dict["notifications_read_at"] = now
        # Remove query keys from update dict
        update_dict.pop("clerk_user_id", None)
        if "email" in update_dict and not payload.clerk_user_id:
            pass  # keep email

        update_dict["updated_at"] = now

        # Handle nested scheme_answers if provided (merge rather than overwrite)
        scheme_answers_update = update_dict.pop("scheme_answers", None)

        set_payload = {**update_dict}
        unset = {}
        clearable_fields = {
            "full_name", "dob", "gender", "marital_status", "state", "district",
            "tehsil", "area_type", "domicile_status", "local_residence_outside",
            "family_id", "occupation", "study_level", "education_course",
            "institution_type", "school_or_college_name", "social_category",
            "caste_certificate_status", "community", "pwd_status",
            "disability_percentage", "minority_status", "income_certificate_status",
            "annual_income", "household_size", "documents", "draft", "language",
        }
        for field in clearable_fields:
            if field in payload.model_fields_set and getattr(payload, field) is None:
                set_payload.pop(field, None)
                unset[field] = ""

        if scheme_answers_update:
            for k, v in scheme_answers_update.items():
                if v is None:
                    set_payload.pop(f"scheme_answers.{k}", None)
                    unset[f"scheme_answers.{k}"] = ""
                else:
                    unset.pop(f"scheme_answers.{k}", None)
                    set_payload[f"scheme_answers.{k}"] = v
            if scheme_answers_update.get("profile:sensitive_consent") is False:
                for sf in cls._SENSITIVE_PROFILE_FIELDS:
                    set_payload.pop(sf, None)
                    unset[sf] = ""

        # Fetch current to recompute completion percentage accurately
        current = profiles_collection.find_one(query) or {}
        merged = {**current, **update_dict}
        for field in list(unset):
            if "." not in field:
                merged.pop(field, None)
        if scheme_answers_update:
            existing_ans = dict(merged.get("scheme_answers") or {})
            for k, v in scheme_answers_update.items():
                if v is None:
                    existing_ans.pop(k, None)
                else:
                    existing_ans[k] = v
            merged["scheme_answers"] = existing_ans
        merged = cls.sanitize_for_consent(merged)

        # Ensure zero overlapping $set / $unset paths or parent/child path collisions
        for k in list(unset):
            if k in set_payload or k.split(".")[0] in set_payload:
                unset.pop(k, None)

        pct, missing = calculate_profile_completion(merged)
        set_payload["profile_completion_percentage"] = pct
        set_payload["missing_core_fields"] = missing

        if payload.clerk_user_id:
            set_payload["clerk_user_id"] = payload.clerk_user_id
        if payload.email:
            set_payload["email"] = payload.email.strip().lower()

        updated_doc = profiles_collection.find_one_and_update(
            query,
            {
                "$set": set_payload,
                **({"$unset": unset} if unset else {}),
                "$setOnInsert": {"created_at": now},
            },
            upsert=True,
            return_document=ReturnDocument.AFTER,
        )

        res = dict(updated_doc)
        if "_id" in res:
            res["_id"] = str(res["_id"])
        return res

    @classmethod
    def to_engine_profile(cls, profile_dict: Dict[str, Any]) -> CitizenProfile:
        """Adapts a citizen_profiles document into the engine's CitizenProfile model."""
        safe = cls.sanitize_for_consent(profile_dict)
        return CitizenProfile(
            household_size=safe.get("household_size"),
            full_name=safe.get("full_name"),
            email=safe.get("email"),
            dob=safe.get("dob"),
            gender=safe.get("gender"),
            marital_status=safe.get("marital_status"),
            state=safe.get("state"),
            district=safe.get("district"),
            tehsil=safe.get("tehsil"),
            area_type=safe.get("area_type"),
            domicile_status=safe.get("domicile_status"),
            local_residence_outside=safe.get("local_residence_outside"),
            occupation=safe.get("occupation"),
            study_level=safe.get("study_level"),
            education_course=safe.get("education_course"),
            institution_type=safe.get("institution_type"),
            school_or_college_name=safe.get("school_or_college_name"),
            annual_income=safe.get("annual_income"),
            social_category=safe.get("social_category"),
            community=safe.get("community"),
            pwd_status=safe.get("pwd_status"),
            disability_percentage=safe.get("disability_percentage"),
            minority_status=safe.get("minority_status"),
            documents=safe.get("documents") or [],
            scheme_answers=safe.get("scheme_answers") or {},
        )
