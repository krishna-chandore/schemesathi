"""
Eligibility Engine for SchemeSathi.

Implements structured scheme eligibility rules, Citizen Profile evaluation,
AND/OR condition trees, missing information prompting, document handling,
active vs application-open distinctions, rule verification, and LLM extraction auditing.
"""

from __future__ import annotations

import json
import os
import re
import math
from datetime import date, datetime, timezone
from zoneinfo import ZoneInfo
from enum import Enum
from typing import Any, Dict, List, Optional, Sequence, Tuple, Union
from pydantic import BaseModel, Field, field_validator

import categories as cat
import indian_states as ist


# --------------------------------------------------------------------------- #
# Enums
# --------------------------------------------------------------------------- #
class ConditionType(str, Enum):
    AGE = "age"
    GENDER = "gender"
    STATE = "state"
    OCCUPATION = "occupation"
    EDUCATION = "education"
    INCOME = "income"
    CATEGORY = "category"
    COMMUNITY = "community"
    DISABILITY = "disability"
    DOCUMENTS = "documents"
    DATE = "date"
    CUSTOM = "custom"


class RuleOperator(str, Enum):
    AND = "AND"
    OR = "OR"


class EvaluationStatus(str, Enum):
    ELIGIBLE = "eligible"
    INELIGIBLE = "ineligible"
    NEEDS_MORE_INFORMATION = "needs_more_information"
    NEEDS_ADMIN_REVIEW = "needs_admin_review"


class ApplicationStatus(str, Enum):
    OPEN = "open"
    CLOSED = "closed"
    UPCOMING = "upcoming"
    ALWAYS_OPEN = "always_open"


class ApprovalStatus(str, Enum):
    APPROVED = "approved"
    PENDING_REVIEW = "pending_review"
    REJECTED = "rejected"
    NEEDS_ADMIN_REVIEW = "needs_admin_review"


# --------------------------------------------------------------------------- #
# Condition & Rule Models
# --------------------------------------------------------------------------- #
class Criterion(BaseModel):
    rule_id: str = Field(description="Unique identifier for this criterion")
    condition_type: ConditionType
    field_name: str = Field(description="Target citizen field name, e.g. 'dob', 'state', 'annual_income'")
    description: str = Field(description="Human-readable description of this eligibility rule")
    
    # Value constraints
    min_value: Optional[float] = None
    max_value: Optional[float] = None
    min_exclusive: bool = False
    max_exclusive: bool = False
    nearest_birthday_upper_bound: bool = False
    allowed_values: Optional[List[str]] = None
    excluded_values: Optional[List[str]] = None
    min_date: Optional[date] = None
    max_date: Optional[date] = None
    exact_value: Optional[Any] = None
    
    # Flags & Behavior
    is_mandatory: bool = True
    mandatory_at_application: bool = False
    question: Optional[str] = Field(
        default=None,
        description="Scheme-specific question to ask citizen if this profile field is missing"
    )
    is_clear: bool = Field(default=True, description="False if LLM or scraper flagged unclear condition")
    unclear_reason: Optional[str] = None


class ConditionGroup(BaseModel):
    operator: RuleOperator = RuleOperator.AND
    conditions: List[Criterion] = Field(default_factory=list)
    subgroups: List[ConditionGroup] = Field(default_factory=list)


class DocumentRequirement(BaseModel):
    doc_name: str
    mandatory_at_application: bool = False
    description: Optional[str] = None
    guidance_url: Optional[str] = None


class ExtractionMetadata(BaseModel):
    llm_model: Optional[str] = None
    llm_version: Optional[str] = "2026-v2"
    llm_used: bool = False
    llm_extracted_fields: List[str] = Field(default_factory=list)
    reprocess_attempts: int = 0
    reprocessed_at: Optional[datetime] = None
    reprocess_reason: Optional[str] = None
    extracted_at: datetime = Field(default_factory=lambda: datetime.now(timezone.utc))
    confidence_score: float = 1.0  # 0.0 to 1.0
    warnings: List[str] = Field(default_factory=list)
    raw_response: Optional[str] = None


class StructuredSchemeRules(BaseModel):
    scheme_key: str
    rule_version: int = 1
    approval_status: ApprovalStatus = ApprovalStatus.PENDING_REVIEW
    approved_by: Optional[str] = None
    approved_at: Optional[datetime] = None
    approval_notes: Optional[str] = None
    
    root_group: ConditionGroup
    required_documents: List[DocumentRequirement] = Field(default_factory=list)
    
    # Audit & Verifiability: Preserve original text alongside structured rules
    original_eligibility_text: Optional[str] = ""
    original_documents_text: Optional[str] = ""
    source_url: Optional[str] = None
    
    # Scraper & Timestamps
    content_hash: Optional[str] = None
    last_seen_at: Optional[datetime] = None
    last_verified_at: Optional[datetime] = None
    consecutive_fetch_failures: int = 0
    
    # Lifecycle & Application Windows
    is_active: bool = True
    application_status: ApplicationStatus = ApplicationStatus.OPEN
    application_start_date: Optional[str] = None  # YYYY-MM-DD
    application_end_date: Optional[str] = None    # YYYY-MM-DD
    official_expiry_date: Optional[str] = None    # YYYY-MM-DD (verified only)
    expiry_verified: bool = False
    
    extraction_metadata: Optional[ExtractionMetadata] = None


# --------------------------------------------------------------------------- #
# Citizen Profile Model
# --------------------------------------------------------------------------- #
class CitizenProfile(BaseModel):
    full_name: Optional[str] = None
    email: Optional[str] = None
    phone: Optional[str] = None
    
    # Core demographic & location
    dob: Optional[str] = None  # YYYY-MM-DD or DD/MM/YYYY or DD-MM-YYYY
    age: Optional[int] = Field(None, ge=0)
    gender: Optional[str] = None
    marital_status: Optional[str] = None
    
    state: Optional[str] = None
    district: Optional[str] = None
    tehsil: Optional[str] = None
    area_type: Optional[str] = None  # rural / urban / peri_urban
    domicile_status: Optional[str] = None  # yes / in_progress / no
    local_residence_outside: Optional[bool] = None
    
    # Occupation & Education
    occupation: Optional[str] = None
    study_level: Optional[str] = None
    education_course: Optional[str] = None
    institution_type: Optional[str] = None
    school_or_college_name: Optional[str] = None
    
    household_size: Optional[int] = Field(None, ge=1)
    # Financial & Social
    annual_income: Optional[Union[float, int, str]] = None
    social_category: Optional[str] = None  # General / OBC / SC / ST / EWS
    community: Optional[str] = None        # Brahmin, minority groups, etc.
    pwd_status: Optional[Union[bool, str]] = None
    disability_percentage: Optional[float] = Field(None, ge=0, le=100)
    minority_status: Optional[Union[bool, str]] = None
    
    # Documents in citizen possession
    documents: List[str] = Field(default_factory=list)
    
    # Scheme-specific answered questions: { question_or_rule_id: answer }
    scheme_answers: Dict[str, Any] = Field(default_factory=dict)

    @field_validator("annual_income", mode="before")
    @classmethod
    def reject_bool_income(cls, value):
        if isinstance(value, bool):
            return None
        return value

    @field_validator("state", "district", "gender", "occupation", "social_category", "pwd_status",
                     "minority_status", "community", "area_type", "study_level", "education_course")
    @classmethod
    def unknown_value(cls, value):
        if isinstance(value, str) and (not value.strip() or value.casefold().startswith(("not sure", "unknown", "not provided"))):
            return None
        return value

    def birth_date(self) -> Optional[date]:
        if not self.dob:
            return None
        value = re.sub(r"\s*([/\-.])\s*", r"\1", self.dob.strip())
        for fmt in ("%Y-%m-%d", "%d/%m/%Y", "%d-%m-%Y", "%Y/%m/%d", "%d.%m.%Y"):
            try:
                return datetime.strptime(value, fmt).date()
            except ValueError:
                continue
        return None

    def calculate_age(self) -> Optional[int]:
        dob = self.birth_date()
        today = _today_ist()
        if dob and dob <= today:
            return today.year - dob.year - ((today.month, today.day) < (dob.month, dob.day))
        if self.dob and re.fullmatch(r"\d{1,3}", self.dob.strip()):
            return int(self.dob.strip())
        if self.age is not None:
            return self.age
        return None

    def get_parsed_income(self) -> Optional[float]:
        """Extract exact numeric annual household income; returns None for ranges, missing, or malformed input."""
        parsed = cat.parse_income_value(self.annual_income)
        return parsed.exact_value

    def get_income_range(self) -> Tuple[Optional[float], Optional[float], str]:
        """Return ``(low, high, kind)`` for exact or ranged household income without taking a midpoint."""
        parsed = cat.parse_income_value(self.annual_income)
        return parsed.low, parsed.high, parsed.kind


# --------------------------------------------------------------------------- #
# Evaluation Results
# --------------------------------------------------------------------------- #
class MissingInfoItem(BaseModel):
    rule_id: str
    field_name: str
    question: str
    description: str


class EvaluationResult(BaseModel):
    scheme_key: str
    scheme_title: str = ""
    status: EvaluationStatus
    match_percentage: int
    is_active: bool
    is_application_open: bool
    application_status: ApplicationStatus
    official_expiry_date: Optional[str] = None
    
    # Diagnostics & Explanation
    passed_conditions: List[str] = Field(default_factory=list)
    failed_conditions: List[str] = Field(default_factory=list)
    missing_information: List[MissingInfoItem] = Field(default_factory=list)
    
    # Document tracking
    available_documents: List[str] = Field(default_factory=list)
    missing_documents: List[str] = Field(default_factory=list)
    mandatory_documents_missing: List[str] = Field(default_factory=list)
    
    # Admin review tracking
    admin_review_reasons: List[str] = Field(default_factory=list)
    
    # Audit & citizen links
    source_url: Optional[str] = None
    original_eligibility_text: Optional[str] = None
    explanation: str = ""


# --------------------------------------------------------------------------- #
# Helpers for Matching Conditions
# --------------------------------------------------------------------------- #
_REAL_DATE = date


def _today_ist() -> date:
    """Return IST date cleanly unless tests patched module `date`."""
    if date is not _REAL_DATE:
        return date.today()
    return datetime.now(ZoneInfo("Asia/Kolkata")).date()


def _norm(text: Any) -> str:
    if text is None:
        return ""
    return re.sub(r"\s+", " ", str(text)).strip().casefold()


def _meets_numeric_bounds(number: float, c: Criterion) -> bool:
    if c.min_value is not None:
        if number <= c.min_value if c.min_exclusive else number < c.min_value:
            return False
    if c.max_value is not None:
        if number >= c.max_value if c.max_exclusive else number > c.max_value:
            return False
    return True


def _norm_for_field(val: Any, cond_type: ConditionType) -> str:
    normed = _norm(val)
    if cond_type == ConditionType.STATE:
        cs = ist.canonical_state(str(val)) if val is not None else None
        return _norm(cs) if cs else normed.removesuffix(" (nct)")
    if cond_type == ConditionType.GENDER:
        cg = cat.canonical_gender(str(val)) if val is not None else None
        return _norm(cg) if cg else ("female" if normed == "women" else normed)
    if cond_type == ConditionType.OCCUPATION:
        co = cat.canonical_occupation(str(val)) if val is not None else None
        return co if co else normed
    return normed


_DOC_ALIAS_GROUPS = (
    ("aadhaar card", "aadhaar card (uidai)"),
    ("pan card", "permanent account number (pan) card"),
    ("voter id card", "voter id card (epic)"),
    ("driving licence", "driving licence (dl)"),
    ("ration card", "ration card (nfsa or state pds)"),
    ("domicile certificate", "state domicile / resident certificate", "domicile / resident certificate"),
    ("aadhaar-linked bank account", "aadhaar-seeded bank account", "aadhaar-linked bank account status"),
    ("income certificate", "annual income certificate"),
    ("bpl card", "below poverty line (bpl) card"),
    ("caste certificate", "digital caste certificate (sc/st/obc)"),
    ("obc non-creamy layer certificate", "obc non-creamy layer (ncl) certificate"),
    ("college bonafide certificate", "college bonafide / enrolment certificate"),
    ("ayushman bharat card", "ayushman bharat (pm-jay) card"),
    ("udid card", "unique disability id (udid) card"),
    ("e-shram registration", "e-shram universal account number (uan)"),
    ("digilocker account", "digilocker verified account"),
)

_DOC_CANONICAL_MAP = {
    alias: group[0]
    for group in _DOC_ALIAS_GROUPS
    for alias in group
}


def _canonical_doc(name: str) -> str:
    n = _norm(name)
    return _DOC_CANONICAL_MAP.get(n, n)


def _is_doc_present(doc_name: str, citizen_docs: Sequence[str]) -> bool:
    target = _canonical_doc(doc_name)
    return bool(target) and target in {_canonical_doc(d) for d in citizen_docs}


# --------------------------------------------------------------------------- #
# Eligibility Evaluator Engine
# --------------------------------------------------------------------------- #
class EligibilityEngine:
    """
    Evaluates citizen profiles against structured scheme rules.
    Respects AND / OR logic, missing fields, document nuances,
    unclear conditions, expiry, and open/closed application windows.
    """

    def evaluate(
        self,
        scheme: StructuredSchemeRules,
        profile: CitizenProfile,
        allow_unapproved: bool = False,
    ) -> EvaluationResult:
        scheme_key = scheme.scheme_key
        passed_conditions: List[str] = []
        failed_conditions: List[str] = []
        missing_info: List[MissingInfoItem] = []
        admin_review_reasons: List[str] = []

        # ------------------------------------------------------------------- #
        # Rule 1: Expiry & Inactivity Check
        # "Expired or inactive schemes: Never recommend them as currently active."
        # ------------------------------------------------------------------- #
        now_date_str = _today_ist().isoformat()
        is_expired = False
        if scheme.official_expiry_date and scheme.expiry_verified:
            if scheme.official_expiry_date < now_date_str:
                is_expired = True

        if not scheme.is_active or is_expired:
            reason = "Scheme is officially inactive or expired."
            return EvaluationResult(
                scheme_key=scheme_key,
                status=EvaluationStatus.INELIGIBLE,
                match_percentage=0,
                is_active=False,
                is_application_open=False,
                application_status=ApplicationStatus.CLOSED,
                official_expiry_date=scheme.official_expiry_date,
                failed_conditions=[reason],
                source_url=scheme.source_url,
                original_eligibility_text=scheme.original_eligibility_text,
                explanation=f"This scheme is currently inactive or expired (expired on: {scheme.official_expiry_date or 'N/A'}). It cannot be applied for.",
            )

        # ------------------------------------------------------------------- #
        # Rule 2: Approval Status Check
        # "Don't allow unapproved rules to participate in eligibility matching."
        # ------------------------------------------------------------------- #
        if scheme.approval_status != ApprovalStatus.APPROVED and not allow_unapproved:
            admin_review_reasons.append(
                f"Rules have not yet been approved by admin (current status: {scheme.approval_status.value})."
            )
            return EvaluationResult(
                scheme_key=scheme_key,
                status=EvaluationStatus.NEEDS_ADMIN_REVIEW,
                match_percentage=50,
                is_active=scheme.is_active,
                is_application_open=False,
                application_status=scheme.application_status,
                official_expiry_date=scheme.official_expiry_date,
                admin_review_reasons=admin_review_reasons,
                source_url=scheme.source_url,
                original_eligibility_text=scheme.original_eligibility_text,
                explanation="This scheme has newly extracted rules awaiting administrator review and approval.",
            )

        # ------------------------------------------------------------------- #
        # Rule 3: Application Status (Active Scheme vs Application Open)
        # "Distinction between a scheme being active and its application being open."
        # ------------------------------------------------------------------- #
        is_app_open = True
        app_status = scheme.application_status
        if scheme.application_end_date and scheme.application_end_date < now_date_str:
            is_app_open = False
            app_status = ApplicationStatus.CLOSED
        elif scheme.application_start_date and scheme.application_start_date > now_date_str:
            is_app_open = False
            app_status = ApplicationStatus.UPCOMING
        elif app_status in (ApplicationStatus.CLOSED, ApplicationStatus.UPCOMING):
            is_app_open = False

        # ------------------------------------------------------------------- #
        # Rule 4: Evaluate Condition Groups (AND / OR Tree)
        # ------------------------------------------------------------------- #
        tree_status, group_passed, group_failed, group_missing, group_unclear = (
            self._evaluate_group(scheme.root_group, profile)
        )
        passed_conditions.extend(group_passed)
        failed_conditions.extend(group_failed)
        missing_info.extend(group_missing)
        admin_review_reasons.extend(group_unclear)

        # ------------------------------------------------------------------- #
        # Rule 5: Documents Evaluation
        # Readiness is self-reported and never changes a rule result.
        # ------------------------------------------------------------------- #
        available_docs: List[str] = []
        missing_docs: List[str] = []
        mandatory_missing: List[str] = []

        for req_doc in scheme.required_documents:
            doc_name = req_doc.doc_name
            if _is_doc_present(doc_name, profile.documents):
                available_docs.append(doc_name)
            else:
                missing_docs.append(doc_name)
                if req_doc.mandatory_at_application:
                    mandatory_missing.append(doc_name)
        # ------------------------------------------------------------------- #
        # Overall Status Determination
        # ------------------------------------------------------------------- #
        # Readiness is separate from the published eligibility conditions.
        final_status = tree_status

        # Calculate match percentage
        total_eval_points = len(passed_conditions) + len(failed_conditions) + len(missing_info)
        if total_eval_points == 0:
            match_percentage = 0
        else:
            passed_weight = len(passed_conditions) * 100.0
            match_percentage = int(passed_weight / total_eval_points)
            if final_status == EvaluationStatus.ELIGIBLE:
                match_percentage = max(85, match_percentage)
            elif final_status == EvaluationStatus.INELIGIBLE:
                match_percentage = min(40, match_percentage)

        # Construct citizen-friendly explanation
        explanation = self._build_explanation(
            final_status,
            passed_conditions,
            failed_conditions,
            missing_info,
            missing_docs,
            is_app_open,
            app_status,
        )

        return EvaluationResult(
            scheme_key=scheme_key,
            status=final_status,
            match_percentage=match_percentage,
            is_active=scheme.is_active,
            is_application_open=is_app_open,
            application_status=app_status,
            official_expiry_date=scheme.official_expiry_date,
            passed_conditions=passed_conditions,
            failed_conditions=failed_conditions,
            missing_information=missing_info,
            available_documents=available_docs,
            missing_documents=missing_docs,
            mandatory_documents_missing=mandatory_missing,
            admin_review_reasons=admin_review_reasons,
            source_url=scheme.source_url,
            original_eligibility_text=scheme.original_eligibility_text,
            explanation=explanation,
        )

    # ----------------------------------------------------------------------- #
    # Condition Group Evaluation (Recursive)
    # ----------------------------------------------------------------------- #
    def _evaluate_group(
        self,
        group: ConditionGroup,
        profile: CitizenProfile,
    ) -> Tuple[EvaluationStatus, List[str], List[str], List[MissingInfoItem], List[str]]:
        passed: List[str] = []
        failed: List[str] = []
        missing: List[MissingInfoItem] = []
        unclear: List[str] = []

        # Evaluate entire branches before combining them. A partially matched
        # AND branch cannot by itself satisfy an enclosing OR.
        children = []
        for criterion in group.conditions:
            if not criterion.is_mandatory:
                continue
            status, msg, question, reason = self._evaluate_criterion(criterion, profile)
            children.append((status, [msg] if status == EvaluationStatus.ELIGIBLE else [],
                             [msg] if status == EvaluationStatus.INELIGIBLE else [],
                             [question] if question else [], [reason] if reason else []))
        children.extend(self._evaluate_group(sub, profile) for sub in group.subgroups)
        E = EvaluationStatus
        if not children:
            return E.NEEDS_ADMIN_REVIEW, [], [], [], ["No applicable mandatory conditions"]
        statuses = {row[0] for row in children}
        if group.operator == RuleOperator.OR:
            for row in children:
                if row[0] == E.ELIGIBLE:
                    return row
            if statuses != {E.INELIGIBLE}:
                children = [row for row in children if row[0] != E.INELIGIBLE]
                statuses.discard(E.INELIGIBLE)
        for _, p, f, m, u in children:
            passed.extend(p)
            failed.extend(f)
            missing.extend(m)
            unclear.extend(u)
        for status in (E.INELIGIBLE, E.NEEDS_ADMIN_REVIEW, E.NEEDS_MORE_INFORMATION, E.ELIGIBLE):
            if status in statuses:
                return status, passed, failed, missing, unclear

    def _evaluate_criterion(self, c: Criterion, p: CitizenProfile):
        E = EvaluationStatus
        t = c.condition_type
        if not c.is_clear:
            return E.NEEDS_ADMIN_REVIEW, "", None, c.unclear_reason or c.description
        answer = p.scheme_answers.get(c.rule_id, p.scheme_answers.get(c.field_name))
        def unknown():
            return E.NEEDS_MORE_INFORMATION, "", MissingInfoItem(
                rule_id=c.rule_id, field_name=c.field_name,
                question=c.question or f"Please provide {c.field_name.replace('_', ' ')}",
                description=c.description), None

        if t in (ConditionType.CUSTOM, ConditionType.DATE, ConditionType.DOCUMENTS) or c.exact_value is not None or c.excluded_values:
            value = answer if answer is not None else p.model_dump().get(c.field_name)
            if t == ConditionType.AGE:
                value = p.calculate_age()
            if t == ConditionType.INCOME:
                if cat.is_personal_income_field(c.field_name):
                    value = answer  # Never substitute household annual_income for personal income
                else:
                    value = answer if answer is not None else p.get_parsed_income()
            if t == ConditionType.DOCUMENTS:
                # Document criteria require an explicit answer, never infer from possession.
                value = answer
            if value is None or (not isinstance(value, (bool, int, float)) and _norm(value) in ("", "unknown", "not provided", "not sure", "prefer not to disclose")):
                return unknown()
            ok = True
            if t == ConditionType.DATE:
                try:
                    day = date.fromisoformat(str(value))
                except ValueError:
                    return unknown()
                ok = (not c.min_date or day >= c.min_date) and (not c.max_date or day <= c.max_date)
            if c.min_value is not None or c.max_value is not None:
                if t == ConditionType.INCOME:
                    parsed = cat.parse_income_value(value)
                    if parsed.kind in ("missing", "invalid"):
                        return unknown()
                    if parsed.kind == "range":
                        lo_ok = _meets_numeric_bounds(parsed.low, c)
                        hi_ok = _meets_numeric_bounds(parsed.high, c)
                        if lo_ok and hi_ok:
                            ok = True
                        elif (c.max_value is not None and (parsed.low >= c.max_value if c.max_exclusive else parsed.low > c.max_value)) or (
                            c.min_value is not None and (parsed.high <= c.min_value if c.min_exclusive else parsed.high < c.min_value)
                        ):
                            ok = False
                        else:
                            return E.NEEDS_MORE_INFORMATION, "", MissingInfoItem(
                                rule_id=c.rule_id, field_name=c.field_name,
                                question=c.question or "Your income range crosses the scheme limit. Please enter exact income.",
                                description=c.description,
                            ), None
                    else:
                        ok &= _meets_numeric_bounds(parsed.low, c)
                else:
                    try:
                        number = float(value)
                    except (TypeError, ValueError):
                        return unknown()
                    if not math.isfinite(number):
                        return unknown()
                    ok &= _meets_numeric_bounds(number, c)
            if c.allowed_values:
                val_bool = cat.normalize_bool_answer(value)
                allowed_bools = [cat.normalize_bool_answer(v) for v in c.allowed_values]
                if val_bool is not None and all(b is not None for b in allowed_bools):
                    ok &= val_bool in allowed_bools
                else:
                    ok &= _norm_for_field(value, t) in [_norm_for_field(v, t) for v in c.allowed_values]
            if c.excluded_values:
                val_bool = cat.normalize_bool_answer(value)
                excl_bools = [cat.normalize_bool_answer(v) for v in c.excluded_values]
                if val_bool is not None and all(b is not None for b in excl_bools):
                    ok &= val_bool not in excl_bools
                else:
                    ok &= _norm_for_field(value, t) not in [_norm_for_field(v, t) for v in c.excluded_values]
            if c.exact_value is not None:
                val_bool = cat.normalize_bool_answer(value)
                exact_bool = cat.normalize_bool_answer(c.exact_value)
                if val_bool is not None and exact_bool is not None:
                    ok &= val_bool == exact_bool
                else:
                    ok &= _norm_for_field(value, t) == _norm_for_field(c.exact_value, t)
            if not (c.allowed_values or c.excluded_values or c.min_date or c.max_date) and all(
                    v is None for v in [c.min_value, c.max_value, c.exact_value]):
                val_bool = cat.normalize_bool_answer(value)
                if val_bool is None:
                    return unknown()
                ok = val_bool
            return (E.ELIGIBLE if ok else E.INELIGIBLE), c.description, None, None

        # Built-in demographic criteria
        if t == ConditionType.AGE:
            age = p.calculate_age()
            if age is None:
                q = c.question or "Please enter your date of birth or age."
                item = MissingInfoItem(
                    rule_id=c.rule_id, field_name="dob", question=q, description=c.description
                )
                return EvaluationStatus.NEEDS_MORE_INFORMATION, "", item, None
            
            if c.min_value is not None and (age <= c.min_value if c.min_exclusive else age < c.min_value):
                rel = "at least" if not c.min_exclusive else "strictly above"
                return (
                    EvaluationStatus.INELIGIBLE,
                    f"Age {age} does not meet {rel} {int(c.min_value)} years ({c.description})",
                    None,
                    None,
                )
            if c.nearest_birthday_upper_bound and age == c.max_value and not c.max_exclusive:
                # Some policies use completed years for entry but the nearest
                # birthday for the upper age. An age in years alone is ambiguous.
                dob = p.birth_date()
                today = _today_ist()
                try:
                    last = dob.replace(year=dob.year + age)
                    upcoming = last.replace(year=last.year + 1)
                    if not last <= today < upcoming or today - last == upcoming - today:
                        raise ValueError
                except (AttributeError, ValueError, OverflowError):
                    return E.NEEDS_MORE_INFORMATION, "", MissingInfoItem(
                        rule_id=c.rule_id, field_name="dob", description=c.description,
                        question="Provide a full birth date (YYYY-MM-DD) or confirm the age boundary with the provider."), None
                if upcoming - today < today - last:
                    return E.INELIGIBLE, f"Nearest birthday exceeds the age limit ({c.description})", None, None
            if c.max_value is not None and (age >= c.max_value if c.max_exclusive else age > c.max_value):
                rel = "strictly below" if c.max_exclusive else "maximum limit of"
                return (
                    EvaluationStatus.INELIGIBLE,
                    f"Age {age} exceeds {rel} {int(c.max_value)} years ({c.description})",
                    None,
                    None,
                )
            return (
                EvaluationStatus.ELIGIBLE,
                f"Age {age} meets requirement ({c.description})",
                None,
                None,
            )

        # 2. GENDER
        if t == ConditionType.GENDER:
            # "Match only when the scheme specifies a restriction"
            if not c.allowed_values or any(_norm(v) in ("all", "any", "both") for v in c.allowed_values):
                return EvaluationStatus.ELIGIBLE, "No gender restriction", None, None
            
            if not p.gender:
                q = c.question or "Please specify your gender."
                item = MissingInfoItem(
                    rule_id=c.rule_id, field_name="gender", question=q, description=c.description
                )
                return EvaluationStatus.NEEDS_MORE_INFORMATION, "", item, None
            
            p_gen = _norm(p.gender)
            allowed = [_norm(x) for x in c.allowed_values]
            if p_gen in allowed or (p_gen == "female" and "women" in allowed):
                return EvaluationStatus.ELIGIBLE, f"Gender ({p.gender}) satisfies {c.description}", None, None
            else:
                return (
                    EvaluationStatus.INELIGIBLE,
                    f"Gender '{p.gender}' does not match allowed criteria: {', '.join(c.allowed_values)}",
                    None,
                    None,
                )

        # 3. STATE & RESIDENCE
        if t == ConditionType.STATE:
            allowed = [_norm(s) for s in (c.allowed_values or [])]
            if not allowed or any(a in ("all india", "india", "central", "national", "all") for a in allowed):
                return EvaluationStatus.ELIGIBLE, "Open to all Indian residents", None, None

            if not p.state:
                q = c.question or "Please select your state of residence."
                item = MissingInfoItem(
                    rule_id=c.rule_id, field_name="state", question=q, description=c.description
                )
                return EvaluationStatus.NEEDS_MORE_INFORMATION, "", item, None

            p_canon = ist.canonical_state(p.state)
            allowed_canon = {ist.canonical_state(s) for s in (c.allowed_values or [])}
            allowed_canon.discard(None)
            p_state = _norm(p.state).removesuffix(" (nct)")
            allowed_norm = [state.removesuffix(" (nct)") for state in allowed]
            if (p_canon and p_canon in allowed_canon) or p_state in allowed_norm:
                return EvaluationStatus.ELIGIBLE, f"Resident of {p.state} ({c.description})", None, None
            else:
                return (
                    EvaluationStatus.INELIGIBLE,
                    f"Scheme is restricted to {', '.join(c.allowed_values)}, but profile state is '{p.state}'",
                    None,
                    None,
                )

        # 4. INCOME (subject-aware: never substitute household annual_income for personal income; supports ranges)
        if t == ConditionType.INCOME:
            is_personal = cat.is_personal_income_field(c.field_name)
            is_student = cat.canonical_occupation(p.occupation) == "student"
            if is_personal:
                raw_inc = answer  # strictly scheme_answers[rule_id or field_name], NEVER p.annual_income
                default_q = (
                    c.question
                    or "What is the applicant's personal annual income (excluding family income)?"
                )
                missing_field = c.field_name
                subj_label = "Personal income"
            else:
                raw_inc = answer if answer is not None else p.annual_income
                default_q = c.question or (
                    "What is your annual household/family income?"
                    if is_student
                    else "What is your annual household income?"
                )
                missing_field = "annual_income" if c.field_name in ("annual_income", "income", "household_income", "family_income") else c.field_name
                subj_label = "Annual household income"

            parsed = cat.parse_income_value(raw_inc)
            if parsed.kind in ("missing", "invalid"):
                item = MissingInfoItem(
                    rule_id=c.rule_id, field_name=missing_field, question=default_q, description=c.description
                )
                return EvaluationStatus.NEEDS_MORE_INFORMATION, "", item, None

            if parsed.kind == "range":
                lo_ok = _meets_numeric_bounds(parsed.low, c)
                hi_ok = _meets_numeric_bounds(parsed.high, c)
                if lo_ok and hi_ok:
                    return (
                        EvaluationStatus.ELIGIBLE,
                        f"{subj_label} range (₹{int(parsed.low):,}–₹{int(parsed.high):,}) satisfies limit ({c.description})",
                        None,
                        None,
                    )
                if (c.max_value is not None and (parsed.low >= c.max_value if c.max_exclusive else parsed.low > c.max_value)) or (
                    c.min_value is not None and (parsed.high <= c.min_value if c.min_exclusive else parsed.high < c.min_value)
                ):
                    return (
                        EvaluationStatus.INELIGIBLE,
                        f"{subj_label} range (₹{int(parsed.low):,}–₹{int(parsed.high):,}) violates limit ({c.description})",
                        None,
                        None,
                    )
                return (
                    EvaluationStatus.NEEDS_MORE_INFORMATION,
                    "",
                    MissingInfoItem(
                        rule_id=c.rule_id,
                        field_name=missing_field,
                        question=c.question or f"Your income range (₹{int(parsed.low):,}–₹{int(parsed.high):,}) crosses the scheme threshold. Please provide your exact income.",
                        description=c.description,
                    ),
                    None,
                )

            income = parsed.low
            if c.max_value is not None and (income >= c.max_value if c.max_exclusive else income > c.max_value):
                cmp_txt = "at or above strict ceiling" if c.max_exclusive else "exceeds maximum threshold"
                return (
                    EvaluationStatus.INELIGIBLE,
                    f"{subj_label} (₹{int(income):,}) {cmp_txt} of ₹{int(c.max_value):,} ({c.description})",
                    None,
                    None,
                )
            if c.min_value is not None and (income <= c.min_value if c.min_exclusive else income < c.min_value):
                cmp_txt = "at or below strict floor" if c.min_exclusive else "is below required minimum"
                return (
                    EvaluationStatus.INELIGIBLE,
                    f"{subj_label} (₹{int(income):,}) {cmp_txt} of ₹{int(c.min_value):,}",
                    None,
                    None,
                )
            return (
                EvaluationStatus.ELIGIBLE,
                f"{subj_label} (₹{int(income):,}) meets limit (₹{int(c.max_value or 0):,})",
                None,
                None,
            )

        # 5. OCCUPATION
        if t == ConditionType.OCCUPATION:
            allowed = [_norm(x) for x in (c.allowed_values or [])]
            if not allowed or "any" in allowed or "all" in allowed:
                return EvaluationStatus.ELIGIBLE, "Open to all occupations", None, None

            occ_val = answer if answer is not None else p.occupation
            if not occ_val or cat.is_unknown_value(occ_val):
                q = c.question or "What is your current occupation (e.g. Student, Farmer, Self-employed)?"
                item = MissingInfoItem(
                    rule_id=c.rule_id, field_name="occupation", question=q, description=c.description
                )
                return EvaluationStatus.NEEDS_MORE_INFORMATION, "", item, None

            if cat.occupation_matches(str(occ_val), c.allowed_values or []):
                return EvaluationStatus.ELIGIBLE, f"Occupation '{occ_val}' matches requirement", None, None
            return (
                EvaluationStatus.INELIGIBLE,
                f"Occupation '{occ_val}' does not match scheme requirement ({', '.join(c.allowed_values)})",
                None,
                None,
            )

        # 6. EDUCATION & INSTITUTION
        if t == ConditionType.EDUCATION:
            # Check custom scheme answers first (e.g. specialized course/institution question)
            ans = p.scheme_answers.get(c.rule_id) or p.scheme_answers.get(c.field_name)
            allowed = [_norm(x) for x in (c.allowed_values or [])]
            if not allowed or "any" in allowed or "all" in allowed:
                return EvaluationStatus.ELIGIBLE, "No education restriction", None, None
            
            if c.field_name == "institution":
                inst = ans or p.school_or_college_name or p.institution_type
                if not inst:
                    q = c.question or f"Are you enrolled in an approved institution matching: {c.description}?"
                    item = MissingInfoItem(
                        rule_id=c.rule_id, field_name="institution", question=q, description=c.description
                    )
                    return EvaluationStatus.NEEDS_MORE_INFORMATION, "", item, None
                norm_inst = _norm(inst)
                if norm_inst in allowed:
                    return EvaluationStatus.ELIGIBLE, f"Institution requirement met: {inst}", None, None
                return EvaluationStatus.INELIGIBLE, f"Institution '{inst}' does not meet requirement: {c.description}", None, None
            
            # General course / study level with strict tier, pursuing-vs-completed, and min-vs-exact checks
            candidate_vals = [ans] if ans else [v for v in (p.education_course, p.study_level) if v]
            if not candidate_vals:
                q = c.question or "What course or education qualification are you currently enrolled in?"
                item = MissingInfoItem(
                    rule_id=c.rule_id, field_name="education_course", question=q, description=c.description
                )
                return EvaluationStatus.NEEDS_MORE_INFORMATION, "", item, None

            if any(_norm(candidate) in ("other", "specify", "partial", "ambiguous") for candidate in candidate_vals):
                q = c.question or f"Please clarify your education level or course for: {c.description}"
                return EvaluationStatus.NEEDS_MORE_INFORMATION, "", MissingInfoItem(
                    rule_id=c.rule_id, field_name="education_course", question=q, description=c.description
                ), None

            desc_cf = (c.description or "").casefold()
            rule_is_min = bool(re.search(r"\b(?:minimum|at\s+least|or\s+above|or\s+higher|and\s+above)\b", desc_cf))
            rule_requires_pursuing = bool(re.search(r"\b(?:pursuing|currently\s+studying|currently\s+enrolled|enrolled\s+in|undergraduate)\b", desc_cf))
            rule_requires_completed = bool(re.search(r"\b(?:passed|completed|degree\s+holder|holder|pass\b|graduate\s+degree)\b", desc_cf)) and not rule_requires_pursuing

            def _edu_tier_info(raw_txt: str) -> tuple[Optional[int], Optional[str], str]:
                t_cf = _norm(raw_txt)
                is_pursuing = bool(re.search(r"\b(?:pursuing|studying|enrolled|appearing|current(?:ly)?)\b", t_cf))
                is_completed = bool(re.search(r"\b(?:passed|completed|pass|holder|awarded)\b", t_cf)) and not is_pursuing
                # Word-boundary checks: 'graduate' must NEVER match 'undergraduate' or 'postgraduate'.
                if re.search(r"\b(?:ph\s*d|phd|doctorate)\b", t_cf):
                    return 6, "phd", "pursuing" if is_pursuing else ("completed" if is_completed else "unspecified")
                if re.search(r"\b(?:post\s*graduate|postgraduate|pg\b|master(?:'?s)?|m\.?\s*(?:a|sc|com|tech|ba|ed)\b)\b", t_cf):
                    return 5, "postgraduate", "pursuing" if is_pursuing else ("completed" if is_completed else "unspecified")
                if re.search(r"\b(?:under\s*graduate|undergraduate|ug\b)\b", t_cf):
                    return 3, "undergraduate", "pursuing" if (is_pursuing or not is_completed) else "completed"
                if re.search(r"\b(?:b\.?\s*(?:a|sc|com|tech|e|ba|ed)\b|bachelor(?:'?s)?)\b", t_cf):
                    if is_pursuing:
                        return 3, "undergraduate", "pursuing"
                    return 4, "graduate", "completed" if is_completed else "unspecified"
                if re.search(r"\b(?:graduate|graduation)\b", t_cf):
                    if is_pursuing:
                        return 3, "undergraduate", "pursuing"
                    return 4, "graduate", "completed" if is_completed else "unspecified"
                if re.search(r"\b(?:diploma|iti|polytechnic)\b", t_cf):
                    return 2, "diploma", "pursuing" if is_pursuing else ("completed" if is_completed else "unspecified")
                if re.search(r"\b(?:12th|class\s*12|10\s*\+\s*2|higher\s+secondary|senior\s+secondary|hsc|intermediate)\b", t_cf):
                    return 1, "12th", "pursuing" if is_pursuing else ("completed" if is_completed else "unspecified")
                if re.search(r"\b(?:10th|class\s*10|matric(?:ulation)?|ssc|secondary)\b", t_cf):
                    return 0, "10th", "pursuing" if is_pursuing else ("completed" if is_completed else "unspecified")
                return None, None, "pursuing" if is_pursuing else ("completed" if is_completed else "unspecified")

            allowed_raw = [x for x in (c.allowed_values or []) if x and str(x).strip()]
            # Match candidate against each allowed requirement strictly
            pursuing_mismatch = False
            for candidate in candidate_vals:
                c_rank, c_tier, c_state = _edu_tier_info(candidate)
                for req_val in allowed_raw:
                    r_rank, r_tier, r_state = _edu_tier_info(req_val)
                    req_pursuing = rule_requires_pursuing or r_state == "pursuing" or r_tier == "undergraduate"
                    req_completed = rule_requires_completed or r_state == "completed"
                    if c_tier is not None and r_tier is not None:
                        if req_pursuing and c_state == "completed":
                            pursuing_mismatch = True
                            continue
                        if req_completed and c_state == "pursuing":
                            pursuing_mismatch = True
                            continue
                        if c_tier == r_tier:
                            return EvaluationStatus.ELIGIBLE, f"Education qualification '{candidate}' matches requirement", None, None
                        # Higher qualification only satisfies when rule explicitly allows minimum/or above
                        if rule_is_min and c_rank is not None and r_rank is not None and c_rank > r_rank:
                            if req_completed and c_state == "pursuing":
                                pursuing_mismatch = True
                                continue
                            # Do not let undergraduate (rank 3) satisfy graduate (rank 4); rank > r_rank prevents that.
                            return EvaluationStatus.ELIGIBLE, f"Education qualification '{candidate}' meets minimum requirement '{req_val}'", None, None
                    elif _norm(candidate) == _norm(req_val):
                        return EvaluationStatus.ELIGIBLE, f"Education qualification '{candidate}' matches requirement", None, None

            val = candidate_vals[0]
            if pursuing_mismatch:
                return (
                    EvaluationStatus.INELIGIBLE,
                    f"Education status '{val}' does not match whether completed or currently pursuing qualification is required: {c.description}",
                    None,
                    None,
                )
            return (
                EvaluationStatus.INELIGIBLE,
                f"Education qualification '{val}' does not match required: {', '.join(c.allowed_values or [c.description])}",
                None,
                None,
            )

        # 7. CATEGORY (Social Category: SC/ST/OBC/EWS/General)
        if t == ConditionType.CATEGORY:
            allowed = [_norm(x) for x in (c.allowed_values or [])]
            if not allowed or "all" in allowed or "any" in allowed:
                return EvaluationStatus.ELIGIBLE, "Open to all social categories", None, None
            
            if not p.social_category:
                q = c.question or "Which social category do you belong to (General, OBC, SC, ST, EWS)?"
                item = MissingInfoItem(
                    rule_id=c.rule_id, field_name="social_category", question=q, description=c.description
                )
                return EvaluationStatus.NEEDS_MORE_INFORMATION, "", item, None
            
            p_cat = _norm(p.social_category)
            if p_cat.split(" (")[0] in allowed:
                return EvaluationStatus.ELIGIBLE, f"Social category ({p.social_category}) matches scheme", None, None
            return (
                EvaluationStatus.INELIGIBLE,
                f"Category '{p.social_category}' does not match scheme target ({', '.join(c.allowed_values)})",
                None,
                None,
            )

        # 8. COMMUNITY
        if t == ConditionType.COMMUNITY:
            allowed = [_norm(x) for x in (c.allowed_values or [])]
            ans = p.scheme_answers.get(c.rule_id) or p.scheme_answers.get("community") or p.community
            if not ans:
                q = c.question or f"Do you belong to the {', '.join(c.allowed_values or ['specified community'])} community?"
                item = MissingInfoItem(
                    rule_id=c.rule_id, field_name="community", question=q, description=c.description
                )
                return EvaluationStatus.NEEDS_MORE_INFORMATION, "", item, None
            
            norm_comm = _norm(ans)
            if norm_comm in allowed:
                return EvaluationStatus.ELIGIBLE, f"Community criteria satisfied: {ans}", None, None
            return (
                EvaluationStatus.INELIGIBLE,
                f"Community '{ans}' does not match required community: {', '.join(c.allowed_values or [])}",
                None,
                None,
            )

        # 9. DISABILITY (PwD)
        if t == ConditionType.DISABILITY:
            pwd_bool = cat.normalize_bool_answer(p.pwd_status)
            if pwd_bool is None and _norm(p.pwd_status) == "pwd":
                pwd_bool = True
            has_pct_bound = c.min_value is not None or c.max_value is not None
            pct = p.disability_percentage
            if pwd_bool is False:
                return EvaluationStatus.INELIGIBLE, "Scheme is restricted to Persons with Disabilities (PwD)", None, None
            if has_pct_bound and pct is not None:
                if c.min_value is not None and (pct <= c.min_value if c.min_exclusive else pct < c.min_value):
                    rel = "strictly above" if c.min_exclusive else "minimum required"
                    return EvaluationStatus.INELIGIBLE, f"Disability percentage ({pct}%) does not meet {rel} {c.min_value}%", None, None
                if c.max_value is not None and (pct >= c.max_value if c.max_exclusive else pct > c.max_value):
                    rel = "strictly below" if c.max_exclusive else "maximum allowed"
                    return EvaluationStatus.INELIGIBLE, f"Disability percentage ({pct}%) exceeds {rel} {c.max_value}%", None, None
                return EvaluationStatus.ELIGIBLE, f"Disability percentage ({pct}%) meets requirement", None, None
            if pwd_bool is None:
                if has_pct_bound:
                    q = c.question or "What is your certified disability percentage?"
                    return EvaluationStatus.NEEDS_MORE_INFORMATION, "", MissingInfoItem(
                        rule_id=c.rule_id, field_name="disability_percentage", question=q, description=c.description
                    ), None
                q = c.question or "Do you have a Person with Disability (PwD) certificate?"
                return EvaluationStatus.NEEDS_MORE_INFORMATION, "", MissingInfoItem(
                    rule_id=c.rule_id, field_name="pwd_status", question=q, description=c.description
                ), None
            if has_pct_bound and pct is None:
                q = c.question or "What is your certified disability percentage?"
                return EvaluationStatus.NEEDS_MORE_INFORMATION, "", MissingInfoItem(
                    rule_id=c.rule_id, field_name="disability_percentage", question=q, description=c.description
                ), None
            return EvaluationStatus.ELIGIBLE, "Disability requirement met", None, None

        # 10. CUSTOM / BESPOKE QUESTIONS
        return E.NEEDS_ADMIN_REVIEW, "", None, "Unsupported criterion"

    def _build_explanation(
        self,
        status: EvaluationStatus,
        passed: List[str],
        failed: List[str],
        missing: List[MissingInfoItem],
        missing_docs: List[str],
        is_app_open: bool,
        app_status: ApplicationStatus,
    ) -> str:
        lines: List[str] = []

        if not is_app_open:
            if app_status == ApplicationStatus.CLOSED:
                lines.append("Note: The application window for this scheme is currently CLOSED.")
            elif app_status == ApplicationStatus.UPCOMING:
                lines.append("Note: The application window for this scheme is UPCOMING.")

        if status == EvaluationStatus.ELIGIBLE:
            lines.append("You appear eligible for this scheme!")
            if passed:
                lines.append(f"Criteria met: {'; '.join(passed[:3])}")
            if missing_docs:
                lines.append(
                    f"Required documents to prepare before applying: {', '.join(missing_docs)}"
                )
        elif status == EvaluationStatus.NEEDS_MORE_INFORMATION:
            lines.append("We need a few more details to confirm your eligibility:")
            for m in missing[:3]:
                lines.append(f"- {m.question}")
        elif status == EvaluationStatus.NEEDS_ADMIN_REVIEW:
            lines.append("This scheme's criteria are currently undergoing verification by administrators.")
        elif status == EvaluationStatus.INELIGIBLE:
            lines.append("You do not currently meet the eligibility criteria for this scheme:")
            for f in failed[:3]:
                lines.append(f"- {f}")

        return "\n".join(lines)


# --------------------------------------------------------------------------- #
# Rule Builder / Extractor with Validation & Verification Auditing
# --------------------------------------------------------------------------- #
class StructuredRuleExtractor:
    """
    Extracts structured eligibility conditions, deadlines, and documents from raw texts
    using heuristic patterns augmented by the inbuilt local FLAN-T5 model (zero external APIs),
    validates every LLM output against the source text, and supports automated reprocessing.
    """

    _MONTHS: Dict[str, int] = {
        "jan": 1, "january": 1, "feb": 2, "february": 2, "mar": 3, "march": 3,
        "apr": 4, "april": 4, "may": 5, "jun": 6, "june": 6, "jul": 7, "july": 7,
        "aug": 8, "august": 8, "sep": 9, "sept": 9, "september": 9,
        "oct": 10, "october": 10, "nov": 11, "november": 11, "dec": 12, "december": 12,
    }
    _NUMBER_WORDS: Dict[str, str] = {
        "eighteen": "18", "nineteen": "19", "twenty": "20", "twenty-one": "21", "twenty one": "21",
        "twenty-five": "25", "twenty five": "25", "thirty": "30", "thirty-five": "35", "thirty five": "35",
        "forty": "40", "forty-five": "45", "forty five": "45", "fifty": "50", "sixty": "60", "sixty-five": "65",
        "two and a half lakh": "2.5 lakh", "two and half lakh": "2.5 lakh",
        "one lakh": "1 lakh", "two lakh": "2 lakh", "three lakh": "3 lakh", "five lakh": "5 lakh",
    }

    @classmethod
    def _normalize_spoken_numbers(cls, text: str) -> str:
        out = text
        for word, repl in cls._NUMBER_WORDS.items():
            out = re.sub(r"\b" + re.escape(word) + r"\b", repl, out, flags=re.I)
        return out

    @classmethod
    def _parse_date_candidate(cls, raw: str) -> Optional[str]:
        s = (raw or "").strip()
        if not s:
            return None
        m = re.search(r"\b(20\d{2})[-/](\d{1,2})[-/](\d{1,2})\b", s)
        if m:
            try:
                return date(int(m.group(1)), int(m.group(2)), int(m.group(3))).isoformat()
            except ValueError:
                return None
        m = re.search(r"\b(\d{1,2})[-/](\d{1,2})[-/](20\d{2})\b", s)
        if m:
            try:
                return date(int(m.group(3)), int(m.group(2)), int(m.group(1))).isoformat()
            except ValueError:
                return None
        m = re.search(
            r"\b(\d{1,2})(?:st|nd|rd|th)?\s+([A-Za-z]+),?\s+(20\d{2})\b", s, re.I
        )
        if m and m.group(2).casefold() in cls._MONTHS:
            try:
                return date(int(m.group(3)), cls._MONTHS[m.group(2).casefold()], int(m.group(1))).isoformat()
            except ValueError:
                return None
        m = re.search(r"\b([A-Za-z]+)\s+(\d{1,2})(?:st|nd|rd|th)?,?\s+(20\d{2})\b", s, re.I)
        if m and m.group(1).casefold() in cls._MONTHS:
            try:
                return date(int(m.group(3)), cls._MONTHS[m.group(1).casefold()], int(m.group(2))).isoformat()
            except ValueError:
                return None
        return None

    @classmethod
    def _extract_dates(cls, text: str) -> Tuple[Optional[str], Optional[str], Optional[str]]:
        if not text:
            return None, None, None
        start_d = end_d = expiry_d = None
        for m in re.finditer(
            r"(?:last\s*date|closing\s*date|deadline|due\s*date|apply\s*(?:before|by|till|until)|closes?\s*(?:on|by))[^.\n;]{0,60}",
            text, re.I,
        ):
            parsed = cls._parse_date_candidate(m.group(0))
            if parsed:
                end_d = parsed
                break
        for m in re.finditer(
            r"(?:opening\s*date|starts?\s*(?:on|from)|commences?\s*(?:on|from)|application\s*starts?)[^.\n;]{0,60}",
            text, re.I,
        ):
            parsed = cls._parse_date_candidate(m.group(0))
            if parsed:
                start_d = parsed
                break
        for m in re.finditer(
            r"(?:valid(?:ity)?\s*(?:till|until|up\s*to)|expire[sd]?\s*(?:on)?|in\s*force\s*(?:till|until))[^.\n;]{0,60}",
            text, re.I,
        ):
            parsed = cls._parse_date_candidate(m.group(0))
            if parsed:
                expiry_d = parsed
                break
        return start_d, end_d, expiry_d

    @staticmethod
    def _run_local_llm_qa(prompts: Dict[str, str], context_text: str, qa_fn: Any = None) -> Tuple[Dict[str, str], Optional[str]]:
        """Query inbuilt local FLAN-T5 model strictly offline (zero external APIs)."""
        if not context_text or not context_text.strip():
            return {}, None
        if qa_fn is not None:
            out: Dict[str, str] = {}
            for key, prompt in prompts.items():
                try:
                    ans = (qa_fn(prompt, context_text) or "").strip()
                    if ans and ans.lower() not in ("none", "n/a", "not mentioned", "unknown", "no"):
                        out[key] = ans
                except Exception:
                    continue
            return out, "local-llm-custom"

        seq_dir = os.getenv("LOCAL_MODEL_DIR", "").strip()
        if not seq_dir or not os.path.isdir(seq_dir):
            return {}, None
        try:
            import evidence as ev
            if not ev._inference.acquire(blocking=False):
                return {}, None
            try:
                tokenizer, model = ev.load_model(seq_dir)
                out = {}
                for key, prompt in prompts.items():
                    tokens = tokenizer(
                        f"question: {prompt} context: {context_text[:1200]}",
                        return_tensors="pt",
                        truncation=True,
                        max_length=512,
                    )
                    ids = model.generate(**tokens, max_new_tokens=48, do_sample=False)
                    ans = tokenizer.decode(ids[0], skip_special_tokens=True).strip()
                    if ans and ans.lower() not in ("none", "n/a", "not mentioned", "unknown"):
                        out[key] = ans
                model_label = os.path.basename(seq_dir.rstrip("\\/")) or "local-seq2seq"
                return out, model_label
            finally:
                ev._inference.release()
        except Exception:
            return {}, None

    @classmethod
    def extract_from_scheme(
        cls,
        scheme_key: str,
        name: str,
        state: Optional[str],
        raw_eligibility: str,
        raw_documents: str,
        source_url: Optional[str] = None,
        auto_approve: bool = False,
        use_local_llm: bool = True,
        local_llm_qa: Any = None,
        reprocess_attempts: int = 0,
        reprocess_reason: Optional[str] = None,
    ) -> StructuredSchemeRules:
        raw_elig_clean = (raw_eligibility or "").strip()
        elig_text = cls._normalize_spoken_numbers(raw_elig_clean)
        docs_text = (raw_documents or "").strip()

        conditions: List[Criterion] = []
        warnings: List[str] = []
        llm_fields: List[str] = []
        llm_answers: Dict[str, str] = {}
        llm_name: Optional[str] = None
        rule_counter = 1

        # 1. State condition: extract strictly from explicit residence/domicile text
        # (never infer domicile eligibility solely from the publishing state government).
        if not ist.is_all_india_text(raw_elig_clean):
            res_mentions = ist.find_state_mentions_in_text(raw_elig_clean, require_residence_context=True)
            pos_states = list(dict.fromkeys(m.state for m in res_mentions if not m.negated))
            if pos_states:
                label = ", ".join(pos_states)
                conditions.append(
                    Criterion(
                        rule_id=f"{scheme_key}_state_{rule_counter}",
                        condition_type=ConditionType.STATE,
                        field_name="state",
                        description=f"Must be a resident of {label}",
                        allowed_values=pos_states,
                        question=f"Are you a permanent resident of {label}?",
                        is_clear=True,
                    )
                )
                rule_counter += 1

        # 2. Heuristic extraction of Age range (e.g. "between 18 and 35 years", "above 18 years", "more than 60 years", "8-19")
        age_between = re.search(r"(?:between|age(?:d)?)\s*(\d{1,2})\s*(?:and|to|-)\s*(\d{1,2})\s*(?:years|yrs)?", elig_text, re.I)
        if age_between:
            min_a, max_a = float(age_between.group(1)), float(age_between.group(2))
            if min_a <= max_a:
                conditions.append(
                    Criterion(
                        rule_id=f"{scheme_key}_age_{rule_counter}",
                        condition_type=ConditionType.AGE,
                        field_name="dob",
                        description=f"Age between {int(min_a)} and {int(max_a)} years",
                        min_value=min_a,
                        max_value=max_a,
                        question=f"Is your age between {int(min_a)} and {int(max_a)}?",
                        is_clear=True,
                    )
                )
                rule_counter += 1
            else:
                warnings.append(f"Inconsistent age range found: {min_a} > {max_a}")
        else:
            def _is_non_age_duration(match: Optional[re.Match]) -> bool:
                if not match:
                    return True
                start = max(0, match.start() - 48)
                end = min(len(elig_text), match.end() + 48)
                pre = elig_text[start:match.start()].lower()
                post = elig_text[match.end():end].lower()
                # If 'age'/'aged' explicitly sits right before, keep it; otherwise reject residence/experience durations.
                if re.search(r"\b(?:age|aged|birth)\b", pre[-18:]) or re.search(r"\bof\s+age\b", post[:16]):
                    return False
                if re.search(r"\b(?:residen\w*|domicile|living|staying|experience|service|standing|operating|registered|functioning|established|period\s+of|working|minimum\s+period)\b", pre):
                    return True
                if re.search(r"\b(?:of\s+(?:residen\w*|domicile|experience|service|standing)|in\s+(?:the\s+)?state|continuously|preceding|prior\s+to)\b", post):
                    return True
                return False

            above_age = re.search(r"(above|more\s*than|greater\s*than|minimum|at\s*least|age\s*is|age\s*should\s*be\s*more\s*than)\s*(\d{1,2})\s*(?:years|yrs)?", elig_text, re.I)
            if _is_non_age_duration(above_age):
                above_age = None
            upper_age = re.search(r"(up\s*to|maximum\s*age|below|less\s*than|under|not\s*exceed(?:ing)?)\s*(\d{1,2})\s*(?:years|yrs)", elig_text, re.I)
            if _is_non_age_duration(upper_age):
                upper_age = None
            if above_age or upper_age:
                min_a = float(above_age.group(2)) if above_age else None
                min_exc = bool(above_age and re.fullmatch(r"above|more\s*than|greater\s*than|age\s*should\s*be\s*more\s*than", above_age.group(1), re.I))
                max_a = float(upper_age.group(2)) if upper_age else None
                max_exc = bool(upper_age and re.fullmatch(r"below|less\s*than|under", upper_age.group(1), re.I))
                if min_a is not None and max_a is not None and (min_a > max_a or (min_a == max_a and (min_exc or max_exc))):
                    warnings.append(f"Inconsistent age bounds: {min_a} vs {max_a}")
                else:
                    desc_parts = []
                    if min_a is not None:
                        lbl = "above" if min_exc else "Minimum age"
                        desc_parts.append(f"Age {lbl} {int(min_a)} years" if min_exc else f"Minimum age {int(min_a)} years")
                    if max_a is not None:
                        lbl = "below" if max_exc else "Maximum age"
                        desc_parts.append(f"Age {lbl} {int(max_a)} years" if max_exc else f"Maximum age {int(max_a)} years")
                    conditions.append(
                        Criterion(
                            rule_id=f"{scheme_key}_age_{rule_counter}",
                            condition_type=ConditionType.AGE,
                            field_name="dob",
                            description=", ".join(desc_parts),
                            min_value=min_a,
                            max_value=max_a,
                            min_exclusive=min_exc,
                            max_exclusive=max_exc,
                            question="What is your date of birth or age?",
                            is_clear=True,
                        )
                    )
                    rule_counter += 1

        # 2b. Senior citizen / Old age / Pension age heuristic
        if re.search(r"\b(vridhavastha|vridh|senior\s*citizen|old\s*age\s*pension)\b", elig_text + " " + name, re.I) and not any(c.condition_type == ConditionType.AGE for c in conditions):
            conditions.append(
                Criterion(
                    rule_id=f"{scheme_key}_age_{rule_counter}",
                    condition_type=ConditionType.AGE,
                    field_name="dob",
                    description="Age must be 60 years or above (Senior Citizen / Old Age)",
                    min_value=60.0,
                    question="Are you 60 years of age or older?",
                    is_clear=True,
                )
            )
            rule_counter += 1

        # 3. Gender restriction heuristic (require explicit eligibility text, never title alone)
        if re.search(r"\b(women|female|girl|girls|widow|kanya|kalyani)\b", elig_text, re.I) and not re.search(r"\bmen\s+and\s+women\b|\bboth\s+male\s+and\s+female\b|\ball\s+genders?\b", elig_text, re.I):
            conditions.append(
                Criterion(
                    rule_id=f"{scheme_key}_gender_{rule_counter}",
                    condition_type=ConditionType.GENDER,
                    field_name="gender",
                    description="Exclusively for Women / Girls",
                    allowed_values=["Female"],
                    question="What is your gender?",
                    is_clear=True,
                )
            )
            rule_counter += 1

        # 4. Income limit heuristic (subject-aware: distinguishes personal vs household/family income)
        inc_match = re.search(
            r"(?:(?P<subj>personal|individual|applicant'?s?\s+own|family|household)\s+(?:annual\s+)?)?"
            r"income\s*(?:of\s+the\s+(?P<subj2>family|household|applicant)\s*)?(?:should\s+|shall\s+|must\s+)?(?:is\s+)?"
            r"(?P<op>not\s*exceed(?:ing)?|less\s*than|below|up\s*to)\s*(?:rs\.?|inr|₹)?\s*(?P<amt>[\d,]+(?:\.\d+)?)\s*(?P<unit>lakhs?|lacs?|crores?)?",
            elig_text,
            re.I,
        )
        if inc_match:
            tail = elig_text[inc_match.end():inc_match.end() + 24].lower()
            is_monthly = bool(re.search(r"^\s*(?:/-)?\s*(?:per\s*month|monthly|p\.?\s*m\.?|/\s*month)\b", tail))
            subj_raw = (inc_match.group("subj") or inc_match.group("subj2") or "").casefold()
            is_personal_subj = any(k in subj_raw for k in ("personal", "individual", "own", "applicant"))
            inc_op = inc_match.group("op")
            inc_exc = bool(re.fullmatch(r"less\s*than|below", inc_op, re.I))
            raw_amt = inc_match.group("amt").replace(",", "")
            unit = (inc_match.group("unit") or "").lower()
            mult = 100000.0 if unit in ("lakh", "lakhs", "lac", "lacs") else (10000000.0 if unit in ("crore", "crores") else 1.0)
            try:
                limit = float(raw_amt) * mult
                if is_monthly:
                    warnings.append(f"Monthly income threshold detected (not annual): {inc_match.group(0)}")
                elif limit < 1000:
                    warnings.append(f"Implausible annual income value ignored: {inc_match.group(0)}")
                else:
                    inc_field = "personal_annual_income" if is_personal_subj else "annual_income"
                    inc_label = "Annual personal income" if is_personal_subj else "Annual family income"
                    conditions.append(
                        Criterion(
                            rule_id=f"{scheme_key}_income_{rule_counter}",
                            condition_type=ConditionType.INCOME,
                            field_name=inc_field,
                            description=f"{inc_label} {'below' if inc_exc else 'up to'} ₹{int(limit):,}",
                            max_value=limit,
                            max_exclusive=inc_exc,
                            question=f"Is your {inc_label.lower()} {'below' if inc_exc else 'up to'} ₹{int(limit):,}?",
                            is_clear=True,
                        )
                    )
                    rule_counter += 1
            except ValueError:
                warnings.append(f"Failed to parse income limit: {inc_match.group(0)}")

        # 5. Social Category (SC / ST / OBC / EWS) & OR alternative detection
        subgroups: List[ConditionGroup] = []
        or_cat_bpl = re.search(
            r"(?:either\s+)?(sc\s*/\s*st(?:\s*/\s*obc)?|scheduled\s*caste(?:s)?|scheduled\s*tribe(?:s)?)"
            r"\s*(?:or|/)\s*(bpl|below\s*poverty\s*line|ews|economically\s*weaker)",
            elig_text,
            re.I,
        )
        if or_cat_bpl:
            cats = ["SC", "ST", "OBC"] if "obc" in or_cat_bpl.group(1).lower() else ["SC", "ST"]
            bpl_tag = "EWS" if "ews" in or_cat_bpl.group(2).lower() or "economically" in or_cat_bpl.group(2).lower() else "BPL"
            alt_conditions = [
                Criterion(
                    rule_id=f"{scheme_key}_or_cat_{rule_counter}",
                    condition_type=ConditionType.CATEGORY,
                    field_name="social_category",
                    description=f"Belong to {'/'.join(cats)} category",
                    allowed_values=cats,
                    question=f"Do you belong to {'/'.join(cats)} category?",
                    is_clear=True,
                ),
                Criterion(
                    rule_id=f"{scheme_key}_or_alt_{rule_counter + 1}",
                    condition_type=ConditionType.CATEGORY if bpl_tag == "EWS" else ConditionType.DOCUMENTS,
                    field_name="social_category" if bpl_tag == "EWS" else "bpl_card_status",
                    description="Belong to EWS category" if bpl_tag == "EWS" else "Hold a valid BPL Card / Below Poverty Line status",
                    allowed_values=["EWS"] if bpl_tag == "EWS" else ["Yes", "yes", "BPL Card"],
                    question="Do you belong to EWS category?" if bpl_tag == "EWS" else "Do you hold a BPL Card / Below Poverty Line status?",
                    is_clear=True,
                ),
            ]
            subgroups.append(ConditionGroup(operator=RuleOperator.OR, conditions=alt_conditions))
            rule_counter += 2
        elif re.search(r"\b(sc\s*/\s*st\s*/\s*obc)\b", elig_text, re.I):
            conditions.append(
                Criterion(
                    rule_id=f"{scheme_key}_cat_{rule_counter}",
                    condition_type=ConditionType.CATEGORY,
                    field_name="social_category",
                    description="Belong to SC, ST or OBC category",
                    allowed_values=["SC", "ST", "OBC"],
                    question="Do you belong to SC, ST or OBC category?",
                    is_clear=True,
                )
            )
            rule_counter += 1
        elif re.search(r"\b(sc\s*/\s*st|scheduled\s*caste|scheduled\s*tribe)\b", elig_text, re.I):
            conditions.append(
                Criterion(
                    rule_id=f"{scheme_key}_cat_{rule_counter}",
                    condition_type=ConditionType.CATEGORY,
                    field_name="social_category",
                    description="Belong to SC or ST category",
                    allowed_values=["SC", "ST"],
                    question="Do you belong to SC or ST category?",
                    is_clear=True,
                )
            )
            rule_counter += 1
        elif re.search(r"\bobc\b", elig_text, re.I):
            conditions.append(
                Criterion(
                    rule_id=f"{scheme_key}_cat_{rule_counter}",
                    condition_type=ConditionType.CATEGORY,
                    field_name="social_category",
                    description="Belong to OBC category",
                    allowed_values=["OBC"],
                    question="Do you belong to OBC category?",
                    is_clear=True,
                )
            )
            rule_counter += 1

        # 6. Community (e.g. Brahmin, Minority, etc.)
        if re.search(r"\bbrahmin\b", elig_text, re.I):
            conditions.append(
                Criterion(
                    rule_id=f"{scheme_key}_comm_{rule_counter}",
                    condition_type=ConditionType.COMMUNITY,
                    field_name="community",
                    description="Belong to Brahmin community",
                    allowed_values=["Brahmin"],
                    question="Do you belong to the Brahmin community?",
                    is_clear=True,
                )
            )
            rule_counter += 1
        elif re.search(r"\b(minority|alpasankhyak|alpsankhyak)\b", elig_text + " " + name, re.I):
            conditions.append(
                Criterion(
                    rule_id=f"{scheme_key}_minority_{rule_counter}",
                    condition_type=ConditionType.CUSTOM,
                    field_name="minority_status",
                    description="Belong to a recognized Minority Community",
                    allowed_values=["Yes", "yes"],
                    question="Do you belong to a recognized minority community?",
                    is_clear=True,
                )
            )
            rule_counter += 1

        # 7. Occupation heuristic (Student, Farmer, Unemployed, Artisan, Worker, etc.)
        # Never infer mandatory occupation restrictions solely from scheme title.
        if re.search(r"\b(student|students|vidyarthi|shiksha|chhatravritti)\b", elig_text, re.I):
            conditions.append(
                Criterion(
                    rule_id=f"{scheme_key}_occ_{rule_counter}",
                    condition_type=ConditionType.OCCUPATION,
                    field_name="occupation",
                    description="Must be a student enrolled in school/college/course",
                    allowed_values=["Student"],
                    question="Are you currently a student?",
                    is_clear=True,
                )
            )
            rule_counter += 1
        elif re.search(r"\b(unemployed|job\s*seekers?)\b", elig_text, re.I):
            conditions.append(
                Criterion(
                    rule_id=f"{scheme_key}_occ_{rule_counter}",
                    condition_type=ConditionType.OCCUPATION,
                    field_name="occupation",
                    description="Must be unemployed / job seeker",
                    allowed_values=["Unemployed"],
                    question="Are you currently unemployed or a job seeker?",
                    is_clear=True,
                )
            )
            rule_counter += 1
        elif re.search(r"\b(agricultural\s+(?:worker|workers|labourer|labourers|laborer|laborers)|farm\s+(?:worker|labourer))\b", elig_text, re.I) and not re.search(r"\b(farmer|farmers|cultivator|kisan|krishak)\b", elig_text, re.I):
            conditions.append(
                Criterion(
                    rule_id=f"{scheme_key}_occ_{rule_counter}",
                    condition_type=ConditionType.OCCUPATION,
                    field_name="occupation",
                    description="Must be an agricultural worker / labourer",
                    allowed_values=["Agricultural Worker"],
                    question="Are you an agricultural worker or farm labourer?",
                    is_clear=True,
                )
            )
            rule_counter += 1
        elif re.search(r"\b(farmer|farmers|cultivator|cultivators|kisan|krishak)\b", elig_text, re.I):
            conditions.append(
                Criterion(
                    rule_id=f"{scheme_key}_occ_{rule_counter}",
                    condition_type=ConditionType.OCCUPATION,
                    field_name="occupation",
                    description="Must be a farmer or agriculturalist",
                    allowed_values=["Farmer"],
                    question="Are you a farmer or cultivator?",
                    is_clear=True,
                )
            )
            rule_counter += 1
        elif re.search(r"\b(construction\s*worker|shramik|karmakaar|labor\s*department|labour\s*department|unorgani[sz]ed\s*worker|registered\s*worker)\b", elig_text, re.I):
            conditions.append(
                Criterion(
                    rule_id=f"{scheme_key}_occ_{rule_counter}",
                    condition_type=ConditionType.OCCUPATION,
                    field_name="occupation",
                    description="Must be a registered construction/labour/unorganized worker",
                    allowed_values=["Registered Worker", "Daily Wage / Construction", "Labor", "Worker"],
                    question="Are you or your parent a registered labour/construction worker?",
                    is_clear=True,
                )
            )
            rule_counter += 1

        # 7b. Disability condition (Divyang)
        if re.search(r"\b(disabled|disability|divyang|handicapped|nisaktjan|visually\s*challenged|orthopedic)\b", elig_text + " " + name, re.I):
            pct_match = re.search(r"(?:at least|minimum|>=|above)?\s*(\d{2,3})\s*%\s*(?:or\s*(?:more|above))?", elig_text, re.I)
            min_pct = float(pct_match.group(1)) if pct_match and 1 <= int(pct_match.group(1)) <= 100 else None
            conditions.append(
                Criterion(
                    rule_id=f"{scheme_key}_pwd_{rule_counter}",
                    condition_type=ConditionType.DISABILITY,
                    field_name="disability_percentage" if min_pct is not None else "pwd_status",
                    description=f"Must have a disability (PwD){f' (minimum {int(min_pct)}%)' if min_pct else ''}",
                    min_value=min_pct,
                    allowed_values=["Yes", "yes"] if min_pct is None else None,
                    question="What is your certified disability percentage?" if min_pct is not None else "Do you have a person with disability (PwD) certificate?",
                    is_clear=True,
                )
            )
            rule_counter += 1

        # 7b-ii. Preserve explicit "Age ... OR ... Disability ..." alternative as an OR group
        if re.search(r"\b(?:age|aged|years?(?:\s+of\s+age)?)\b[^.;]{0,30}\bor\b[^.;]{0,40}\b(?:disab\w*|divyang|pwd)\b", elig_text, re.I):
            age_c = next((c for c in conditions if c.condition_type == ConditionType.AGE), None)
            pwd_c = next((c for c in conditions if c.condition_type == ConditionType.DISABILITY), None)
            if age_c and pwd_c:
                conditions = [c for c in conditions if c is not age_c and c is not pwd_c]
                subgroups.append(ConditionGroup(operator=RuleOperator.OR, conditions=[age_c, pwd_c]))

        # 7b-iii. Vehicle ownership exclusion
        if re.search(r"\b(?:four[-\s]?wheel\w*|car|tractor|motor\s*vehicle)\b[^.;]{0,35}\b(?:not\s+eligible|ineligible|excluded?)\b|\b(?:not\s+eligible|ineligible|excluded?)\b[^.;]{0,35}\b(?:four[-\s]?wheel\w*|car|tractor|motor\s*vehicle)\b", elig_text, re.I):
            conditions.append(
                Criterion(
                    rule_id=f"{scheme_key}_excl_vehicle_{rule_counter}",
                    condition_type=ConditionType.CUSTOM,
                    field_name="owns_four_wheeler",
                    description="Four-wheeler owners are excluded",
                    excluded_values=["Yes"],
                    question="Do you or your household own a four-wheeler?",
                    is_clear=True,
                )
            )
            rule_counter += 1

        # 7c. Death / Funeral / Ex-gratia specific condition
        if re.search(r"\b(antim\s*sanskar|antyeshti|funeral|cremat|death\s*certificate|deceased)\b", elig_text + " " + name, re.I):
            conditions.append(
                Criterion(
                    rule_id=f"{scheme_key}_event_{rule_counter}",
                    condition_type=ConditionType.CUSTOM,
                    field_name="family_bereavement_status",
                    description="Requires unfortunate death/bereavement of registered family member",
                    allowed_values=["Yes", "deceased"],
                    question="Has there been an unfortunate death of an eligible registered worker in the family?",
                    is_mandatory=True,
                    is_clear=True,
                )
            )
            rule_counter += 1

        # 7d. Education level heuristic (10th, 12th, Diploma, Graduate, Postgraduate)
        edu_vals: List[str] = []
        if re.search(r"\b(10th|matric(?:ulation)?|ssc)\b", elig_text, re.I):
            edu_vals.extend(["10th Pass", "Class 10"])
        if re.search(r"\b(12th|higher\s*secondary|senior\s*secondary|hsc|intermediate)\b", elig_text, re.I):
            edu_vals.extend(["12th Pass", "Class 12"])
        if re.search(r"\b(iti|polytechnic|diploma)\b", elig_text, re.I):
            edu_vals.append("Diploma")
        if re.search(r"\b(graduate|bachelor|undergraduate|degree\s*holder)\b", elig_text, re.I):
            edu_vals.append("Graduate")
        if re.search(r"\b(post\s*graduate|postgraduate|master'?s)\b", elig_text, re.I):
            edu_vals.append("Postgraduate")
        if edu_vals:
            dedup_edu = list(dict.fromkeys(edu_vals))
            conditions.append(
                Criterion(
                    rule_id=f"{scheme_key}_edu_{rule_counter}",
                    condition_type=ConditionType.EDUCATION,
                    field_name="education_course",
                    description=f"Education qualification: {', '.join(dedup_edu)}",
                    allowed_values=dedup_edu,
                    question="What is your highest education qualification or current course?",
                    is_clear=True,
                )
            )
            rule_counter += 1

        # 7e. Income-tax, Govt Employee & Institutional exclusions + OR occupation alternatives
        if re.search(
            r"(?:small\s+and\s+marginal\s+farmer|landholding\s+farmer)[^.;]{0,30}\bor\b[^.;]{0,40}(?:landless|tenant|sharecropper|agricultural\s*labou?rer)",
            elig_text,
            re.I,
        ):
            # Replace simple Farmer-only rule if already added with inclusive OR group
            conditions = [c for c in conditions if not (c.condition_type == ConditionType.OCCUPATION and c.allowed_values == ["Farmer"])]
            subgroups.append(
                ConditionGroup(
                    operator=RuleOperator.OR,
                    conditions=[
                        Criterion(
                            rule_id=f"{scheme_key}_or_farmer_{rule_counter}",
                            condition_type=ConditionType.OCCUPATION,
                            field_name="occupation",
                            description="Small or marginal / landholding farmer",
                            allowed_values=["Farmer"],
                            question="Are you a farmer or cultivator?",
                            is_clear=True,
                        ),
                        Criterion(
                            rule_id=f"{scheme_key}_or_labour_{rule_counter + 1}",
                            condition_type=ConditionType.OCCUPATION,
                            field_name="occupation",
                            description="Landless / tenant agricultural labourer",
                            allowed_values=["Daily Wage / Construction", "Agricultural Labourer", "Tenant Farmer"],
                            question="Are you a landless or tenant agricultural labourer?",
                            is_clear=True,
                        ),
                    ],
                )
            )
            rule_counter += 2

        if re.search(r"\b(?:income[-\s]*tax\s*pay(?:er|ee)|paying\s*income\s*tax)\b", elig_text, re.I):
            conditions.append(
                Criterion(
                    rule_id=f"{scheme_key}_excl_tax_{rule_counter}",
                    condition_type=ConditionType.CUSTOM,
                    field_name="income_tax_payer",
                    description="Applicant or family member must not be an income tax payer",
                    excluded_values=["Yes", "yes", "true", "True"],
                    question="Are you or a household member an income tax payer?",
                    is_clear=True,
                )
            )
            rule_counter += 1

        if re.search(r"\b(?:serving\s+or\s+retired\s+government|government\s+(?:employee|servant)s?\s+(?:are\s+)?(?:not\s+eligible|excluded)|exclud(?:es|ing)[^.;]{0,40}government\s+employee)", elig_text, re.I):
            conditions.append(
                Criterion(
                    rule_id=f"{scheme_key}_excl_govt_{rule_counter}",
                    condition_type=ConditionType.CUSTOM,
                    field_name="govt_employee",
                    description="Serving or retired government employees are excluded",
                    excluded_values=["Yes", "yes", "true", "True"],
                    question="Are you or an immediate family member a serving or retired government employee?",
                    is_clear=True,
                )
            )
            rule_counter += 1

        if re.search(r"\b(?:institutional\s+land\s*holders?)\b[^.;]{0,30}\b(?:exclud(?:ed|es|ing)?|not\s+eligible|ineligible)|(?:exclud(?:ed|es|ing)?|not\s+eligible)[^.;]{0,30}\binstitutional\s+land\s*holders?", elig_text, re.I):
            conditions.append(
                Criterion(
                    rule_id=f"{scheme_key}_excl_inst_{rule_counter}",
                    condition_type=ConditionType.CUSTOM,
                    field_name="institutional_landholder",
                    description="Institutional landholders are excluded",
                    excluded_values=["Yes", "yes", "true", "True"],
                    question="Is the application on behalf of an institutional landholder?",
                    is_clear=True,
                )
            )
            rule_counter += 1

        # 7f. Local inbuilt LLM extraction (strictly grounded: every extracted value must verify against source text)
        start_date, end_date, expiry_date = cls._extract_dates(elig_text + "\n" + docs_text)
        has_age = any(c.condition_type == ConditionType.AGE for c in conditions)
        has_inc = any(c.condition_type == ConditionType.INCOME for c in conditions)
        has_occ = any(c.condition_type == ConditionType.OCCUPATION for c in conditions) or any(
            c.condition_type == ConditionType.OCCUPATION for sg in subgroups for c in sg.conditions
        )
        has_cat = any(c.condition_type == ConditionType.CATEGORY for c in conditions) or any(
            c.condition_type == ConditionType.CATEGORY for sg in subgroups for c in sg.conditions
        )
        has_edu = any(c.condition_type == ConditionType.EDUCATION for c in conditions)
        has_excl = any(bool(c.excluded_values) for c in conditions)

        if use_local_llm and elig_text and (not has_age or not has_inc or not has_occ or not end_date or not has_cat or not has_edu or not has_excl):
            prompts: Dict[str, str] = {}
            if not has_age:
                prompts["age"] = "What is the minimum or maximum age limit in years?"
            if not has_inc:
                prompts["income"] = "What is the maximum annual family income limit in rupees?"
            if not has_occ:
                prompts["occupation"] = "Which target group or occupation (student, farmer, worker, woman, senior citizen, artisan, business) is eligible?"
            if not has_cat:
                prompts["category"] = "Which social category (SC, ST, OBC, EWS, Minority, General) is required?"
            if not has_edu:
                prompts["education"] = "What minimum educational qualification (10th, 12th, Diploma, Graduate, Postgraduate) is required?"
            if not has_excl:
                prompts["exclusions"] = "Who is excluded or not eligible under this scheme?"
            if not end_date:
                prompts["deadline"] = "What is the last date or closing date to apply?"
            llm_answers, llm_name = cls._run_local_llm_qa(prompts, f"{elig_text}\n{docs_text}", qa_fn=local_llm_qa)

            source_fold = (raw_elig_clean + " " + docs_text).casefold()
            if "income" in llm_answers and not has_inc:
                ans_norm = cls._normalize_spoken_numbers(llm_answers["income"])
                m_inc = re.search(r"([\d\.,]+)\s*(lakh|lac)?", ans_norm, re.I)
                if m_inc:
                    num_raw = m_inc.group(1).replace(",", "")
                    if num_raw in source_fold.replace(",", "") or (m_inc.group(2) and m_inc.group(2).lower() in source_fold):
                        try:
                            lim = float(num_raw) * (100000.0 if m_inc.group(2) else 1.0)
                            if lim > 0:
                                # Detect strict inequality ('below'/'less than'/'under') in LLM answer or matching source clause
                                exc_pat = r"(?:below|less\s*than|under)\s*(?:rs\.?|inr|₹)?\s*" + re.escape(m_inc.group(1).replace(",", ""))
                                inc_exc = bool(
                                    re.search(r"\b(?:below|less\s*than|under)\b", ans_norm, re.I)
                                    or re.search(exc_pat, elig_text.replace(",", ""), re.I)
                                )
                                conditions.append(
                                    Criterion(
                                        rule_id=f"{scheme_key}_income_{rule_counter}",
                                        condition_type=ConditionType.INCOME,
                                        field_name="annual_income",
                                        description=f"Annual family income {'below' if inc_exc else 'up to'} ₹{int(lim):,}",
                                        max_value=lim,
                                        max_exclusive=inc_exc,
                                        question=f"Is your annual family income {'below' if inc_exc else 'up to'} ₹{int(lim):,}?",
                                        is_clear=True,
                                    )
                                )
                                rule_counter += 1
                                llm_fields.append("annual_income")
                        except ValueError:
                            pass
            if "age" in llm_answers and not has_age:
                ans_norm = cls._normalize_spoken_numbers(llm_answers["age"])
                nums = re.findall(r"\b(\d{1,2})\b", ans_norm)
                norm_src_digits = set(re.findall(r"\b\d+\b", elig_text))
                valid_nums = [int(n) for n in nums if n in norm_src_digits and 0 <= int(n) <= 100]
                if len(valid_nums) >= 2 and min(valid_nums[:2]) <= max(valid_nums[:2]):
                    lo, hi = float(min(valid_nums[:2])), float(max(valid_nums[:2]))
                    conditions.append(
                        Criterion(
                            rule_id=f"{scheme_key}_age_{rule_counter}",
                            condition_type=ConditionType.AGE,
                            field_name="dob",
                            description=f"Age between {int(lo)} and {int(hi)} years",
                            min_value=lo,
                            max_value=hi,
                            question=f"Is your age between {int(lo)} and {int(hi)}?",
                            is_clear=True,
                        )
                    )
                    rule_counter += 1
                    llm_fields.append("age")
                elif len(valid_nums) == 1:
                    val = float(valid_nums[0])
                    is_upper = bool(re.search(r"below|under|max|up\s*to", ans_norm, re.I))
                    is_exc = bool(
                        re.search(r"\b(?:below|less\s*than|under|above|more\s*than|greater\s*than)\b", ans_norm, re.I)
                        or re.search(
                            rf"(?:below|less\s*than|under|above|more\s*than|greater\s*than)\s*{int(val)}\b",
                            elig_text,
                            re.I,
                        )
                    )
                    conditions.append(
                        Criterion(
                            rule_id=f"{scheme_key}_age_{rule_counter}",
                            condition_type=ConditionType.AGE,
                            field_name="dob",
                            description=(
                                f"Age {'below' if is_upper else 'above'} {int(val)} years"
                                if is_exc
                                else f"{'Maximum' if is_upper else 'Minimum'} age {int(val)} years"
                            ),
                            max_value=val if is_upper else None,
                            min_value=None if is_upper else val,
                            max_exclusive=is_exc if is_upper else False,
                            min_exclusive=False if is_upper else is_exc,
                            question="What is your date of birth or age?",
                            is_clear=True,
                        )
                    )
                    rule_counter += 1
                    llm_fields.append("age")

            # Consume LLM occupation answer cleanly when grounded in source text
            if "occupation" in llm_answers and not has_occ:
                occ_ans = llm_answers["occupation"].casefold()
                occ_map = (
                    (("student", "scholar", "learner", "college", "school"), "Student", "Must be a student", "Are you currently a student?"),
                    (("farmer", "cultivator", "kisan", "krishak", "agricult"), "Farmer", "Must be a farmer or cultivator", "Are you a farmer or cultivator?"),
                    (("worker", "labour", "labor", "shramik", "artisan", "craftsman"), "Worker", "Must be a registered worker or artisan", "Are you a worker or artisan?"),
                    (("business", "entrepreneur", "msme", "self-employed", "vendor"), "Self-Employed", "Must be self-employed or business owner", "Are you self-employed or a business owner?"),
                )
                for keywords, canonical, desc, qtext in occ_map:
                    if any(k in occ_ans for k in keywords) and any(k in source_fold for k in keywords):
                        conditions.append(
                            Criterion(
                                rule_id=f"{scheme_key}_occ_{rule_counter}",
                                condition_type=ConditionType.OCCUPATION,
                                field_name="occupation",
                                description=desc,
                                allowed_values=[canonical],
                                question=qtext,
                                is_clear=True,
                            )
                        )
                        rule_counter += 1
                        llm_fields.append("occupation")
                        break

            # Consume LLM social category answer when verified against source text
            if "category" in llm_answers and not has_cat:
                cat_ans = llm_answers["category"].casefold()
                found_cats: List[str] = []
                if ("sc" in cat_ans or "scheduled caste" in cat_ans) and ("sc" in source_fold or "scheduled caste" in source_fold):
                    found_cats.append("SC")
                if ("st" in cat_ans or "scheduled tribe" in cat_ans) and ("st" in source_fold or "scheduled tribe" in source_fold):
                    found_cats.append("ST")
                if ("obc" in cat_ans or "other backward" in cat_ans) and ("obc" in source_fold or "other backward" in source_fold):
                    found_cats.append("OBC")
                if ("ews" in cat_ans or "economically weaker" in cat_ans) and ("ews" in source_fold or "economically weaker" in source_fold):
                    found_cats.append("EWS")
                if found_cats:
                    conditions.append(
                        Criterion(
                            rule_id=f"{scheme_key}_cat_{rule_counter}",
                            condition_type=ConditionType.CATEGORY,
                            field_name="social_category",
                            description=f"Belong to {'/'.join(found_cats)} category",
                            allowed_values=found_cats,
                            question=f"Do you belong to {'/'.join(found_cats)} category?",
                            is_clear=True,
                        )
                    )
                    rule_counter += 1
                    llm_fields.append("social_category")

            # Consume LLM exclusions answer strictly when echoed in exclusion context
            if "exclusions" in llm_answers and not has_excl:
                excl_ans = llm_answers["exclusions"].casefold()
                if "tax" in excl_ans and re.search(r"tax", source_fold):
                    conditions.append(
                        Criterion(
                            rule_id=f"{scheme_key}_excl_tax_{rule_counter}",
                            condition_type=ConditionType.CUSTOM,
                            field_name="income_tax_payer",
                            description="Applicant or family member must not be an income tax payer",
                            excluded_values=["Yes", "yes", "true", "True"],
                            question="Are you or a household member an income tax payer?",
                            is_clear=True,
                        )
                    )
                    rule_counter += 1
                    llm_fields.append("income_tax_payer")
                if any(k in excl_ans for k in ("government", "govt")) and re.search(r"government|govt", source_fold):
                    conditions.append(
                        Criterion(
                            rule_id=f"{scheme_key}_excl_govt_{rule_counter}",
                            condition_type=ConditionType.CUSTOM,
                            field_name="govt_employee",
                            description="Serving or retired government employees are excluded",
                            excluded_values=["Yes", "yes", "true", "True"],
                            question="Are you or an immediate family member a serving or retired government employee?",
                            is_clear=True,
                        )
                    )
                    rule_counter += 1
                    llm_fields.append("govt_employee")

            # Exact deadline verification: require exact parsed ISO date from an explicit full date in source text (NEVER year alone!)
            if "deadline" in llm_answers and not end_date:
                cand_date = cls._parse_date_candidate(llm_answers["deadline"])
                if cand_date:
                    source_dates = {
                        cls._parse_date_candidate(m.group(0))
                        for m in re.finditer(
                            r"(?:\b20\d{2}[-/]\d{1,2}[-/]\d{1,2}\b|\b\d{1,2}[-/]\d{1,2}[-/]20\d{2}\b|"
                            r"\b\d{1,2}(?:st|nd|rd|th)?\s+[A-Za-z]+,?\s+20\d{2}\b|"
                            r"\b[A-Za-z]+\s+\d{1,2}(?:st|nd|rd|th)?,?\s+20\d{2}\b)",
                            raw_elig_clean + "\n" + docs_text,
                        )
                    }
                    if cand_date in source_dates:
                        end_date = cand_date
                        llm_fields.append("application_end_date")

        # 8. Clause-level completeness & ambiguity check (detect partial extractions too!)
        has_unclear = False
        extracted_fields_set = {c.field_name for c in conditions} | {c.field_name for sg in subgroups for c in sg.conditions}
        unmapped_constraint_re = re.compile(
            r"(?:\b(?:minimum|at\s+least|not\s+more\s+than)\s+\d+\s*%|\b(?:marks|score|cgpa|grade|hectare|acre|bigha)\b|"
            r"\b(?:other\s+pension|not\s+receiving|unless|provided\s+that|subject\s+to\s+condition|artisan|weaver|handloom|passbook)\b)",
            re.I,
        )
        unmapped_clauses: List[str] = []
        for clause in re.split(r"(?<=[.;\n])\s*", elig_text):
            c_clean = clause.strip()
            if len(c_clean) >= 24 and unmapped_constraint_re.search(c_clean):
                # Check whether a dedicated criterion already represents this specific constraint
                cf = c_clean.casefold()
                covered_pct = ("disability_percentage" in extracted_fields_set or "pwd_status" in extracted_fields_set) and ("disab" in cf or "divyang" in cf or "pwd" in cf)
                if not covered_pct:
                    unmapped_clauses.append(c_clean)

        if len(elig_text) > 30 and not conditions and not subgroups:
            conditions.append(
                Criterion(
                    rule_id=f"{scheme_key}_custom_{rule_counter}",
                    condition_type=ConditionType.CUSTOM,
                    field_name="general_eligibility",
                    description=elig_text[:200] + ("..." if len(elig_text) > 200 else ""),
                    is_clear=False,
                    unclear_reason="Text contains descriptive conditions requiring review or enriched official source text.",
                )
            )
            rule_counter += 1
            has_unclear = True
            warnings.append("Eligibility text contains unstructured rules marked for review.")
        elif unmapped_clauses:
            conditions.append(
                Criterion(
                    rule_id=f"{scheme_key}_partial_{rule_counter}",
                    condition_type=ConditionType.CUSTOM,
                    field_name="unmapped_requirement",
                    description=unmapped_clauses[0][:200],
                    is_clear=False,
                    unclear_reason="Partial extraction: unmapped conditional clause requires review or stronger rule mapping.",
                )
            )
            rule_counter += 1
            has_unclear = True
            warnings.append(f"Partial extraction: {len(unmapped_clauses)} clause(s) require manual/source review.")

        # Parse required documents (never split on individual digits like 'Class 10th' or 'Form 16',
        # and skip markdown headings or generic catch-all prose lines).
        required_docs: List[DocumentRequirement] = []
        if docs_text:
            raw_doc_items = re.split(r"(?:[\n\r•;]+|(?<![\w/+.-])\d+\.\s+|(?<![\w])-\s+|,\s*)", docs_text)
            skip_doc_re = re.compile(
                r"^(?:documents?\s+required(?:\s+at\s+(?:the\s+)?application\s+stage)?|required\s+documents?|supporting\s+documents?|list\s+of\s+documents?|other\s+(?:relevant\s+)?documents?|any\s+(?:other\s+)?documents?\s+(?:as\s+)?required.*)$",
                re.I,
            )
            for item in raw_doc_items:
                clean_item = re.sub(r"^[#*\s]+|[#*\s]+$", "", item).strip(" .,-():*#").strip()
                if len(clean_item) <= 2 or len(clean_item) > 120:
                    continue
                if skip_doc_re.match(clean_item):
                    continue
                mandatory = bool(re.search(r"mandatory|essential|must possess|at the time of application", clean_item, re.I))
                required_docs.append(
                    DocumentRequirement(
                        doc_name=clean_item,
                        mandatory_at_application=mandatory,
                        description=clean_item,
                    )
                )

        # Build StructuredSchemeRules (never auto-approves uncertain items)
        approval_status = ApprovalStatus.APPROVED if auto_approve and not has_unclear else (
            ApprovalStatus.NEEDS_ADMIN_REVIEW if has_unclear else ApprovalStatus.PENDING_REVIEW
        )

        def _count_clear(g: ConditionGroup) -> int:
            return sum(1 for c in g.conditions if c.is_clear) + sum(_count_clear(sg) for sg in g.subgroups)

        root_group = ConditionGroup(
            operator=RuleOperator.AND,
            conditions=conditions,
            subgroups=subgroups,
        )

        clear_count = _count_clear(root_group)
        conf = 0.40 if has_unclear else (min(0.98, 0.72 + clear_count * 0.06) if clear_count else 0.65)
        model_tag = f"{llm_name}+heuristic-v2" if llm_name else "rule-heuristic-extractor-v2"

        today_str = _today_ist().isoformat()
        app_status = ApplicationStatus.OPEN
        is_active = True
        if expiry_date and expiry_date < today_str:
            app_status = ApplicationStatus.CLOSED
            is_active = False
        elif end_date and end_date < today_str:
            app_status = ApplicationStatus.CLOSED
        elif start_date and start_date > today_str:
            app_status = ApplicationStatus.UPCOMING

        metadata = ExtractionMetadata(
            llm_model=model_tag,
            llm_version="2.0.0",
            llm_used=bool(llm_name),
            llm_extracted_fields=llm_fields,
            reprocess_attempts=reprocess_attempts,
            reprocessed_at=datetime.now(timezone.utc) if reprocess_attempts > 0 else None,
            reprocess_reason=reprocess_reason,
            extracted_at=datetime.now(timezone.utc),
            confidence_score=round(conf, 2),
            warnings=warnings,
            raw_response=json.dumps(llm_answers, ensure_ascii=False) if llm_answers else None,
        )

        return StructuredSchemeRules(
            scheme_key=scheme_key,
            rule_version=1,
            approval_status=approval_status,
            root_group=root_group,
            required_documents=required_docs,
            original_eligibility_text=raw_eligibility,
            original_documents_text=raw_documents,
            source_url=source_url,
            is_active=is_active,
            application_status=app_status,
            application_start_date=start_date,
            application_end_date=end_date,
            official_expiry_date=expiry_date,
            last_seen_at=datetime.now(timezone.utc),
            last_verified_at=datetime.now(timezone.utc) if auto_approve else None,
            extraction_metadata=metadata,
        )

    @classmethod
    def reprocess_scheme_doc(
        cls,
        doc: Dict[str, Any],
        extra_eligibility_text: Optional[str] = None,
        local_llm_qa: Any = None,
        reason: str = "uncertain_or_incomplete_rules",
    ) -> StructuredSchemeRules:
        """Re-extract structured rules for an incomplete/uncertain scheme document."""
        data = doc.get("data") or {}
        existing_meta = (doc.get("structured_rules") or {}).get("extraction_metadata") or {}
        prev_attempts = int(existing_meta.get("reprocess_attempts") or 0)
        parts = [
            data.get("eligibility") or data.get("Eligibility Criteria") or doc.get("original_eligibility_text") or "",
            extra_eligibility_text or "",
        ]
        # Fallback to description / benefits only when eligibility field was sparse
        if len(" ".join(p.strip() for p in parts if p).strip()) < 35:
            parts.extend([data.get("description") or "", data.get("application_process") or ""])
        combined_elig = "\n".join(p.strip() for p in parts if p and p.strip())
        docs_raw = (
            data.get("documents_required")
            or data.get("Documents Required")
            or doc.get("original_documents_text")
            or ""
        )
        return cls.extract_from_scheme(
            scheme_key=doc.get("scheme_key") or data.get("slug") or "unknown",
            name=doc.get("name") or data.get("title") or "Scheme",
            state=doc.get("state") or data.get("state"),
            raw_eligibility=combined_elig,
            raw_documents=docs_raw,
            source_url=doc.get("source_url") or data.get("official_link") or data.get("url"),
            auto_approve=False,
            use_local_llm=True,
            local_llm_qa=local_llm_qa,
            reprocess_attempts=prev_attempts + 1,
            reprocess_reason=reason,
        )
