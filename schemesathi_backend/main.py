import os
import re
from datetime import date, datetime, timezone
from zoneinfo import ZoneInfo
from typing import Literal
from collections import defaultdict, deque
from time import monotonic
from threading import Lock
from fastapi.responses import JSONResponse
from fastapi.exceptions import RequestValidationError
from database import client, db
from listing_verifier import PENDING
from official_sources import public_url
from evidence import Passage, collect, guidance, answer, verified, official, criteria
from auth_security import get_optional_clerk_user, require_owner, require_reviewer
from typing import Any, Dict, List, Optional

from fastapi import BackgroundTasks, FastAPI, HTTPException, Query, Depends, Request
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel, Field
from pymongo import UpdateOne
from pymongo.errors import DuplicateKeyError, PyMongoError

from form import FormData, collection as form_collection, save_form
from eligibility.eligibility_engine import (
    ApprovalStatus,
    ApplicationStatus,
    CitizenProfile,
    EligibilityEngine,
    EvaluationStatus,
    StructuredRuleExtractor,
    StructuredSchemeRules,
)
from user_profile_service import (
    UserProfileService,
    UserSyncPayload,
    CitizenProfileUpdatePayload,
)
from auth_security import (
    ClerkUser,
    get_current_clerk_user,
    get_optional_clerk_user,
)

schemes_collection = db[os.getenv("SCHEMES_COLLECTION", "schemes")]
snapshots_collection = db["eligibility_snapshots"]
notifications_collection = db["notifications"]
worker_runs_collection = db["worker_runs"]
tasks_collection = db["background_tasks"]


def _get_matcher():
    from eligibility.eligibility_matcher import BackgroundEligibilityMatcher
    import user_profile_service as ups
    return BackgroundEligibilityMatcher(
        schemes_col=schemes_collection,
        profiles_col=ups.profiles_collection,
        snapshots_col=snapshots_collection,
        notifications_col=notifications_collection,
    )


def _enqueue_and_schedule_recompute(clerk_user_id: str, background_tasks: Optional[BackgroundTasks] = None) -> None:
    try:
        from eligibility.eligibility_matcher import BackgroundTaskQueue
        queue = BackgroundTaskQueue(tasks_collection)
        queue.enqueue_user_recompute(clerk_user_id)
        if background_tasks is not None:
            background_tasks.add_task(queue.process_pending, _get_matcher(), 25)
    except Exception:
        pass

app = FastAPI(title="SchemeSathi API & Eligibility Engine")

_requests = defaultdict(deque)
_rate_lock = Lock()


_REAL_DATE = date


def _today_ist() -> date:
    if date is not _REAL_DATE:
        return date.today()
    return datetime.now(ZoneInfo("Asia/Kolkata")).date()


def _client_ip(request: Request) -> str:
    if os.getenv("TRUST_PROXY_HEADERS") == "1":
        forwarded = request.headers.get("x-forwarded-for", "").split(",")[0].strip()
        if forwarded:
            return forwarded
    return request.client.host if request.client else "local"


@app.middleware("http")
async def limit_expensive_requests(request: Request, call_next):
    path = request.url.path
    if request.method == "POST" and (path.endswith("/ask") or path.endswith("/review")
                                     or path == "/assistant/chat"
                                     or path in ("/eligibility/recommendations", "/documents/preview", "/submit")):
        limit = int(os.getenv("GUIDANCE_REQUESTS_PER_MINUTE", "30"))
        client_ip = _client_ip(request)
        endpoint_tag = path.rsplit("/", 1)[-1]
        allowed = None
        try:
            import redis_cache
            allowed = redis_cache.distributed_rate_limit(f"{client_ip}:{endpoint_tag}", limit, 60)
        except Exception:
            allowed = None
        if allowed is False:
            return JSONResponse({"detail": "Please retry in a minute."}, status_code=429)
        if allowed is None:
            key = (client_ip, endpoint_tag)
            now = monotonic()
            with _rate_lock:
                recent = _requests[key]
                while recent and recent[0] <= now - 60:
                    recent.popleft()
                if len(recent) >= limit:
                    return JSONResponse({"detail": "Please retry in a minute."}, status_code=429)
                recent.append(now)
                if len(_requests) > 2000:
                    for address in list(_requests):
                        if _requests[address][-1] <= now - 60:
                            del _requests[address]
    response = await call_next(request)
    response.headers["Cache-Control"] = "no-store"
    return response


app.add_middleware(
    CORSMiddleware,
    allow_origins=[
        o.strip()
        for o in os.getenv("CORS_ORIGINS", "http://127.0.0.1:8080,http://localhost:8080").split(",")
        if o.strip()
    ],
    allow_methods=["*"],
    allow_headers=["*"],
)


# ── Profile Helpers ─────────────────────────────────────────────────────────
@app.exception_handler(PyMongoError)
async def database_error(request, exc):
    return JSONResponse({"detail": "Database unavailable. Please retry."}, status_code=503)


@app.exception_handler(RequestValidationError)
async def invalid_request(request, exc):
    return JSONResponse({"detail": "Check the submitted fields."}, status_code=422)


@app.get("/health/database")
def check_database():
    client.admin.command("ping")
    return {"status": "ok"}


@app.get("/health/worker")
def check_worker_health():
    try:
        latest = worker_runs_collection.find_one({}, {"_id": 0}, sort=[("finished_at", -1)])
        if not latest:
            return {"status": "idle", "last_run": None}
        for key in ("started_at", "finished_at"):
            if isinstance(latest.get(key), datetime):
                latest[key] = latest[key].isoformat()
        return {"status": latest.get("status", "unknown"), "last_run": latest}
    except PyMongoError:
        raise HTTPException(status_code=503, detail="Database unavailable. Please retry.") from None


def public_data(doc, supported=True):
    data = doc.get("data", {})
    fields = ["kind", "title", "categories", "tags", "level", "ministry"]
    if supported:
        fields.extend(["description", "benefits", "eligibility", "documents_required",
                       "application_mode", "application_process", "exclusions"])
    result = {k: data[k] for k in fields if k in data}
    for key in ("url", "official_link", "apply_link"):
        if supported and official(data.get(key)):
            result[key] = data[key]
    result["apply_links"] = [url for url in data.get("apply_links") or []
                             if supported and isinstance(url, str) and official(url)]
    return result


def directory_record(doc):
    proof = doc.get("listing")
    data = doc.get("data") or {}
    if not isinstance(proof, dict) or not proof.get("url"):
        raw_source = data.get("official_link") or data.get("apply_link") or doc.get("source_url") or data.get("url")
        source = public_url(raw_source) if raw_source else None
        return {
            "scheme_key": doc.get("scheme_key"),
            "name": doc.get("name") or data.get("title") or "",
            "state": doc.get("state") or "All India",
            "verification_scope": "catalogue_imported",
            "verified_at": None,
            "source_url": source,
            "authority": data.get("ministry"),
            "source_page": None,
            "source_quote": None,
            "data": {
                "title": doc.get("name") or data.get("title") or "",
                "level": data.get("level"),
                "categories": data.get("categories") or [],
                "description": (data.get("description") or "")[:500],
            },
        }
    source = public_url(proof["url"])
    if not source:
        raise HTTPException(404, "Official source unavailable")
    return {"scheme_key": doc["scheme_key"], "name": doc["name"], "state": doc["state"],
            "verification_scope": "official_listing", "verified_at": proof["checked_at"],
            "source_url": source, "authority": proof["authority"],
            "source_page": proof.get("page"), "source_quote": proof["quote"],
            "data": {"title": doc["name"], "level": data.get("level"),
                     "categories": data.get("categories") or [], "description": ""}}


def catalogue_record(doc):
    if doc.get("published") is not True:
        return directory_record(doc)
    doc.pop("listing", None)
    current = bool(verified(doc, _get_scheme_rules_from_doc(doc)))
    doc["data"] = public_data(doc, current)
    doc["evidence_available"] = current
    if not current or not official(doc.get("source_url")):
        doc["source_url"] = None
    for name in ("structured_rules", "content_hash", "evidence_conflict", "evidence_unavailable", "citations"):
        doc.pop(name, None)
    return doc


def public_filter():
    return {"published": True, "approval_status": "approved", "is_active": {"$ne": False},
            "$and": [{"$or": [{"official_expiry_date": None},
                               {"official_expiry_date": {"$gte": _today_ist().isoformat()}}]}]}


def catalogue_filter():
    # Show all active, non-expired schemes in the browse catalogue.
    # Eligibility decisions still strictly use public_filter() (approved rules only).
    active_imported = {
        "is_active": {"$ne": False},
        "$or": [
            {"official_expiry_date": None},
            {"official_expiry_date": {"$gte": _today_ist().isoformat()}},
        ],
    }
    return active_imported


def lookup(key, include_listing=False):
    query = catalogue_filter() if include_listing else public_filter()
    doc = schemes_collection.find_one({**query, "scheme_key": key}, {"_id": 0, "history": 0})
    if not doc:
        raise HTTPException(404, "Published scheme not found")
    return doc


def _build_citizen_profile(req, user):
    if req.profile:
        profile = req.profile.model_copy(deep=True)
    elif user:
        saved = UserProfileService.get_profile(clerk_user_id=user.clerk_user_id) or {}
        profile = UserProfileService.to_engine_profile(saved)
    elif req.email or req.clerk_user_id:
        raise HTTPException(401, "Profile access requires a session")
    else:
        profile = CitizenProfile()
    answers_in = dict(req.answers or {})
    if profile.scheme_answers.get("profile:sensitive_consent") is False and answers_in.get("profile:sensitive_consent") is not True:
        for k in list(answers_in):
            if k in UserProfileService._SENSITIVE_PROFILE_FIELDS or UserProfileService._SENSITIVE_ANSWER_RE.search(k):
                answers_in.pop(k, None)
    for field, value in answers_in.items():
        # Flutter sends both the rule ID and the requested field. A rule named
        # "age" can request a full date of birth, which is not an integer age.
        if field == "age" and "dob" in answers_in and answers_in["dob"] == value:
            continue
        if field in {"age", "dob", "state", "gender", "occupation", "annual_income",
                     "social_category", "community", "disability_percentage", "pwd_status",
                     "education_course", "household_size"}:
            try:
                profile = CitizenProfile.model_validate({**profile.model_dump(), field: value})
            except ValueError:
                raise HTTPException(422, "Invalid answer")
    profile.scheme_answers.update(answers_in)
    return profile


def _get_scheme_rules_from_doc(doc: Dict[str, Any]) -> StructuredSchemeRules:
    """Load StructuredSchemeRules from Mongo doc or synthesize with extractor."""
    if "structured_rules" in doc and isinstance(doc["structured_rules"], dict):
        try:
            return StructuredSchemeRules.model_validate(doc["structured_rules"])
        except Exception:
            pass

    # Extract on-the-fly from raw fields
    data = doc.get("data") or {}
    raw_elig = (
        data.get("eligibility")
        or data.get("Eligibility Criteria")
        or data.get("Eligibility (General)")
        or doc.get("original_eligibility_text")
        or ""
    )
    raw_docs = (
        data.get("documents_required")
        or data.get("Documents Required")
        or doc.get("original_documents_text")
        or ""
    )
    source_url = doc.get("source_url") or data.get("official_link") or data.get("url")
    scheme_key = doc.get("scheme_key") or data.get("slug") or str(doc.get("_id", "unknown"))
    name = doc.get("name") or data.get("title") or "Scheme"
    state = doc.get("state") or data.get("state")

    rules = StructuredRuleExtractor.extract_from_scheme(
        scheme_key=scheme_key,
        name=name,
        state=state,
        raw_eligibility=raw_elig,
        raw_documents=raw_docs,
        source_url=source_url,
        auto_approve=False,
    )
    return rules


# ── Health ──────────────────────────────────────────────────────────────────
@app.get("/")
def root():
    return {
        "status": "ok",
        "service": "SchemeSathi API & Eligibility Engine",
        "timestamp": datetime.now(timezone.utc).isoformat(),
    }


# ── Citizen form submission & Profile Management ────────────────────────────
@app.post("/users/sync")
def sync_clerk_user(payload: UserSyncPayload, user: ClerkUser = Depends(get_current_clerk_user)):
    payload.clerk_user_id = user.clerk_user_id
    payload.email = user.email
    return UserProfileService.sync_clerk_user(payload)


@app.get("/profiles/me")
def get_current_profile(user: ClerkUser = Depends(require_owner)):
    profile = UserProfileService.get_profile(clerk_user_id=user.clerk_user_id)
    if not profile:
        raise HTTPException(404, "Profile not found")
    return profile


@app.put("/profiles/me")
def update_current_profile(
    payload: CitizenProfileUpdatePayload,
    background_tasks: BackgroundTasks,
    user: ClerkUser = Depends(require_owner),
):
    payload.clerk_user_id = user.clerk_user_id
    payload.email = user.email
    try:
        updated = UserProfileService.update_profile(payload)
        if payload.notifications_read_at is not None:
            try:
                notifications_collection.update_many(
                    {"clerk_user_id": user.clerk_user_id, "is_read": {"$ne": True}},
                    {"$set": {"is_read": True, "read_at": datetime.now(timezone.utc)}},
                )
            except Exception:
                pass
        elif payload.draft is None:
            _enqueue_and_schedule_recompute(user.clerk_user_id, background_tasks)
        return updated
    except ValueError:
        raise HTTPException(422, "Check profile fields and reminder dates")


@app.post("/submit")
def submit_form(
    data: FormData,
    background_tasks: BackgroundTasks,
    user: ClerkUser = Depends(require_owner),
):
    data.clerk_user_id = user.clerk_user_id
    data.email = user.email
    res = save_form(data)
    _enqueue_and_schedule_recompute(user.clerk_user_id, background_tasks)
    return res


@app.get("/profile")
def get_user_profile(user: ClerkUser = Depends(require_owner)):
    doc = UserProfileService.get_profile(clerk_user_id=user.clerk_user_id)
    return {**(doc or {}), "exists": bool(doc and (doc.get("submitted") or doc.get("dob")))}


@app.get("/submissions")
def my_submissions(limit: int = Query(10, ge=1, le=50), user: ClerkUser = Depends(require_owner)):
    return list(form_collection.find({"clerk_user_id": user.clerk_user_id}, {"_id": 0})
                .sort("submitted_at", -1).limit(limit))


def catalogue_query(state=None, q=None, category=None, level=None):
    query_clauses = [catalogue_filter()]

    # 1. State filter: if a citizen selects their state, include their state's schemes
    # PLUS nationwide Central schemes so central benefits are never hidden!
    if state and state.strip().lower() != "all states" and state.strip().lower() != "all":
        escaped_state = re.escape(state.strip())
        central_regex = re.compile(r"^(all\s*india|national|central)$", re.IGNORECASE)
        query_clauses.append({
            "$or": [
                {"state": re.compile(f"^{escaped_state}$", re.IGNORECASE)},
                {"state": central_regex},
                {"data.level": re.compile(r"^central", re.IGNORECASE)},
            ]
        })

    # 2. Category filter
    if category and category.strip().lower() != "all":
        escaped_cat = re.escape(category.strip())
        cat_regex = re.compile(escaped_cat, re.IGNORECASE)
        query_clauses.append({
            "$or": [
                {"data.categories": cat_regex},
                {"published": True, "data.tags": cat_regex},
            ]
        })

    # 3. Level filter
    if level and level.strip().lower() != "all" and "eligible" not in level.strip().lower():
        lvl = level.strip().lower()
        if lvl == "central":
            query_clauses.append({
                "$or": [
                    {"data.level": re.compile(r"^central$", re.IGNORECASE)},
                    {"state": re.compile(r"^central$", re.IGNORECASE)},
                ]
            })
        elif lvl == "state":
            query_clauses.append({"data.level": re.compile(r"^state", re.IGNORECASE)})

    # 4. Search query tokens: split on whitespace, hyphen, underscore, slash, parenthesis
    if q and q.strip():
        clean_q = q.strip()[:100]
        tokens = [re.escape(t) for t in re.split(r"[\s\-_/()]+", clean_q) if t][:5]
        for t in tokens:
            r = re.compile(t, re.IGNORECASE)
            query_clauses.append({
                "$or": [
                    {"name": r},
                    {"data.title": r},
                    {"published": True, "data.tags": r},
                    {"published": True, "data.description": r},
                    {"published": True, "data.ministry": r},
                ]
            })

    return {"$and": query_clauses}


@app.get("/schemes/categories")
def categories():
    return {"categories": sorted(x for x in schemes_collection.distinct("data.categories", catalogue_filter())
                                 if isinstance(x, str) and x.strip())}


@app.get("/schemes")
def get_schemes(
    state: str = Query(None, description="Filter by state name (case-insensitive)"),
    q: Optional[str] = Query(None, max_length=100, description="Search keyword across title, name, and tags"),
    category: Optional[str] = Query(None, max_length=100, description="Filter by sector / category"),
    level: Optional[str] = Query(None, max_length=50, description="Filter by level: Central or State"),
    limit: int = Query(500, ge=1, le=10000),
    skip: int = Query(0, ge=0),
):
    """
    Return schemes from the 'schemes' collection.
    Includes scheme_key, active/application state, and source url.
    Supports secure regex search across name, data.title, and data.tags,
    as well as state, category, and level filtering.
    """
    try:
        query = catalogue_query(state, q, category, level)
        cursor = (
            schemes_collection.find(
                query,
                {
                    "_id": 0,
                    "scheme_key": 1,
                    "name": 1,
                    "state": 1,
                    "source_url": 1,
                    "is_active": 1,
                    "application_status": 1,
                    "official_expiry_date": 1,
                    "approval_status": 1, "listing": 1,
                    "data.kind": 1,
                    "data.title": 1,
                    "data.description": 1,
                    "data.ministry": 1,
                    "data.level": 1,
                    "data.categories": 1,
                    "data.tags": 1,
                    "data.benefits": 1,
                    "data.url": 1,
                    "data.eligibility": 1,
                    "data.documents_required": 1,
                    "data.official_link": 1,
                    "data.application_mode": 1,
                    "data.application_process": 1,
                    "data.apply_link": 1,
                    "data.apply_links": 1,
                    "data.exclusions": 1,
                    "structured_rules": 1, "citations": 1, "published": 1, "content_hash": 1,
                    "evidence_unavailable": 1, "evidence_conflict": 1,
                },
            )
            .sort([("state", 1), ("name", 1), ("scheme_key", 1)])
            .skip(skip)
            .limit(limit)
        )
        return {"schemes": [catalogue_record(doc) for doc in cursor]}
    except PyMongoError:
        raise HTTPException(status_code=503, detail="Database unavailable. Please retry.") from None


@app.get("/schemes/latest")
def get_latest_schemes(
    state: Optional[str] = Query(None, description="Optional state filter"),
    limit: int = Query(10, ge=1, le=50),
):
    """
    Return the newest / latest schemes added to the platform, sorted by latest insertion (_id descending).
    Optionally prioritized by citizen state or Central/All India level.
    """
    try:
        query = catalogue_query(state)

        # Fetch more candidates to ensure we return `limit` distinct schemes
        fetch_limit = min(limit * 4, 150)
        cursor = (
            schemes_collection.find(
                query,
                {
                    "_id": 1,
                    "scheme_key": 1,
                    "name": 1,
                    "state": 1,
                    "source_url": 1,
                    "is_active": 1,
                    "application_status": 1,
                    "official_expiry_date": 1,
                    "approval_status": 1, "listing": 1,
                    "created_at": 1,
                    "updated_at": 1,
                    "structured_rules": 1, "citations": 1, "published": 1, "content_hash": 1,
                    "evidence_unavailable": 1, "evidence_conflict": 1,
                    "data.kind": 1,
                    "data.title": 1,
                    "data.description": 1,
                    "data.ministry": 1,
                    "data.level": 1,
                    "data.categories": 1,
                    "data.tags": 1,
                    "data.benefits": 1,
                    "data.url": 1,
                    "data.eligibility": 1,
                    "data.documents_required": 1,
                    "data.official_link": 1,
                    "data.application_mode": 1,
                    "data.application_process": 1,
                    "data.apply_link": 1,
                    "data.apply_links": 1,
                },
            )
            .sort([("published_at", -1), ("listing.checked_at", -1), ("_id", -1)])
            .limit(fetch_limit)
        )

        results = []
        seen_titles = set()
        for doc in cursor:
            # Deduplicate by normalized scheme title so central schemes duplicated across states only appear once
            title = (doc.get("data", {}).get("title") or doc.get("name") or "").strip().lower()
            if not title or title in seen_titles:
                continue
            seen_titles.add(title)

            # Format object id and generation time
            gen_time = getattr(doc["_id"], "generation_time", None)
            doc["_id"] = str(doc["_id"])
            doc["created_at"] = doc.get("created_at") or gen_time
            if isinstance(doc["created_at"], datetime):
                doc["created_at"] = doc["created_at"].isoformat()
            if isinstance(doc.get("updated_at"), datetime):
                doc["updated_at"] = doc["updated_at"].isoformat()
            doc["is_new"] = True
            results.append(catalogue_record(doc))
            if len(results) >= limit:
                break

        return {"schemes": results, "count": len(results)}
    except PyMongoError:
        raise HTTPException(status_code=503, detail="Database unavailable. Please retry.") from None


@app.get("/schemes/states")
def list_states():
    """Return the list of all states that have schemes stored in the database."""
    try:
        states = schemes_collection.distinct("state", catalogue_filter())
        return {"states": sorted(x for x in states if isinstance(x, str) and x.strip())}
    except PyMongoError:
        raise HTTPException(status_code=503, detail="Database unavailable. Please retry.") from None


@app.get("/schemes/count")
def count_schemes(
    state: str = Query(None),
    q: Optional[str] = Query(None, max_length=100),
    category: Optional[str] = Query(None, max_length=100),
    level: Optional[str] = Query(None, max_length=50),
):
    """Return the total number of schemes, optionally filtered by state, query, category, and level."""
    try:
        query = catalogue_query(state, q, category, level)
        return {"count": schemes_collection.count_documents(query)}
    except PyMongoError:
        raise HTTPException(status_code=503, detail="Database unavailable. Please retry.") from None


# ── Structured Eligibility Rules & Citizen Matching Endpoints ───────────────

class SingleSchemeCheckRequest(BaseModel):
    scheme_key: str
    clerk_user_id: Optional[str] = None
    email: Optional[str] = None
    profile: Optional[CitizenProfile] = None
    answers: Optional[Dict[str, Any]] = Field(default_factory=dict)
    allow_unapproved: bool = False


class RecommendationsRequest(BaseModel):
    clerk_user_id: Optional[str] = None
    email: Optional[str] = None
    profile: Optional[CitizenProfile] = None
    answers: Optional[Dict[str, Any]] = Field(default_factory=dict)
    state: Optional[str] = None
    limit: int = Field(default=100, ge=1, le=500)
    allow_unapproved: bool = False


class AdminReviewRequest(BaseModel):
    action: Literal["approve", "reject", "needs_admin_review", "update", "withdraw"]
    evidence: list[Passage] = Field(default_factory=list, max_length=50)
    admin_name: str = Field(default="Admin")
    notes: Optional[str] = None
    official_expiry_date: Optional[str] = None  # YYYY-MM-DD
    application_status: Optional[str] = None    # "open", "closed", "upcoming", "always_open"
    structured_rules: Optional[Dict[str, Any]] = None


@app.post("/eligibility/check")
def check_single_scheme_eligibility(
    req: SingleSchemeCheckRequest,
    current_user: Optional[ClerkUser] = Depends(get_optional_clerk_user),
):
    """
    Check eligibility of a citizen for a single scheme by scheme_key.
    Returns structured results including passed/failed conditions,
    missing info with scheme-specific questions, document checklist, and status.
    Derives clerk_user_id securely from verified session token if provided.
    """
    try:
        doc = lookup(req.scheme_key, include_listing=True)
        profile = _build_citizen_profile(req, current_user)
        if doc.get("published") is not True:
            listing = directory_record(doc)
            return {"scheme_key": req.scheme_key, "scheme_title": listing["name"],
                    "verification_scope": listing["verification_scope"], "source_url": listing["source_url"],
                    "status": "needs_more_information", "criteria": [], "citations": [], "checklist": [],
                    "missing_information": [], "passed_conditions": [], "failed_conditions": [],
                    "explanation": "Official listing only. Eligibility rules have not been reviewed."}
        rules = _get_scheme_rules_from_doc(doc)
        result = guidance(doc, rules, profile)
        result["scheme_title"] = doc.get("name") or doc.get("data", {}).get("title") or req.scheme_key
        return result
    except PyMongoError:
        raise


@app.post("/eligibility/recommendations")
def get_personalized_recommendations(
    req: RecommendationsRequest,
    current_user: Optional[ClerkUser] = Depends(get_optional_clerk_user),
):
    """
    Evaluates citizen profile against schemes in the database.
    Categorizes results into:
      - 'eligible': citizen satisfies conditions (ranked by match_percentage)
      - 'needs_more_information': citizen missing fields, includes scheme-specific questions
      - 'application_closed': citizen is qualified, but application window is closed/upcoming
      - 'ineligible': conditions not met
    Derives identity securely from verified session token if provided.
    """
    try:
        profile = _build_citizen_profile(req, current_user)
        state_to_query = req.state or profile.state

        query: Dict[str, Any] = public_filter()
        if state_to_query and state_to_query.strip().lower() != "all states":
            escaped = re.escape(state_to_query.strip())
            # Match state or Central / All India
            query["$or"] = [
                {"state": re.compile(f"^{escaped}$", re.IGNORECASE)},
                {"state": re.compile(r"^(all\s*india|national|central)$", re.IGNORECASE)},
                {"data.level": re.compile(r"central", re.IGNORECASE)},
            ]

        docs = schemes_collection.find(query, {"history": 0})

        eligible_list: List[Dict[str, Any]] = []
        needs_more_info_list: List[Dict[str, Any]] = []
        application_closed_list: List[Dict[str, Any]] = []
        ineligible_list: List[Dict[str, Any]] = []

        for doc in docs:
            scheme_rules = _get_scheme_rules_from_doc(doc)
            res_dict = guidance(doc, scheme_rules, profile)
            title = doc.get("data", {}).get("title") or doc.get("name") or scheme_rules.scheme_key
            res_dict["scheme_title"] = res_dict["name"] = res_dict["title"] = title
            res_dict["category"] = (
                doc.get("data", {}).get("categories")
                or doc.get("data", {}).get("category")
                or "General"
            )
            res_dict["benefits"] = doc.get("data", {}).get("benefits") or ""
            res_dict["description"] = doc.get("data", {}).get("description") or ""
            res_dict["level"] = doc.get("data", {}).get("level") or ""
            res_dict["state"] = doc.get("state") or doc.get("data", {}).get("state")
            res_dict["tags"] = doc.get("data", {}).get("tags") or []
            data = public_data(doc, bool(res_dict["citations"]))
            res_dict["data"] = data
            res_dict["official_link"] = res_dict["source_url"]
            for key in ("apply_link", "apply_links", "application_process", "application_mode",
                        "documents_required", "eligibility", "benefits", "description"):
                res_dict[key] = data.get(key)

            if res_dict["status"] == EvaluationStatus.ELIGIBLE:
                if not res_dict["is_application_open"]:
                    application_closed_list.append(res_dict)
                else:
                    eligible_list.append(res_dict)
            elif res_dict["status"] == EvaluationStatus.NEEDS_MORE_INFORMATION:
                needs_more_info_list.append(res_dict)
            else:
                ineligible_list.append(res_dict)

        # Sort eligible schemes by relevance score:
        # Prioritize schemes matching the user's specific occupation / demographic context
        user_occ = (profile.occupation or "").lower()

        def _relevance_sort_key(item: Dict[str, Any]) -> tuple:
            title = (item.get("scheme_title") or "").lower()
            cat = str(item.get("category") or "").lower()
            desc = (item.get("description") or "").lower()
            
            # Occupation relevance boost
            occ_boost = 0
            if "student" in user_occ:
                if any(k in title or k in cat or k in desc for k in ["scholarship", "education", "student", "shiksha", "chatravriti", "chhatravritti"]):
                    occ_boost = 2
                elif any(k in title or k in cat for k in ["agriculture", "gau", "krshak", "farmer"]):
                    occ_boost = -1  # Deprioritize agricultural schemes for students
            elif "farmer" in user_occ:
                if any(k in title or k in cat or k in desc for k in ["kisan", "farmer", "agriculture", "krishi", "krshak", "gau"]):
                    occ_boost = 2
            
            # Match percentage primary, then occupation relevance
            return (item.get("match_percentage", 0), occ_boost)

        eligible_list.sort(key=_relevance_sort_key, reverse=True)
        needs_more_info_list.sort(key=_relevance_sort_key, reverse=True)

        total = sum(map(len, (eligible_list, needs_more_info_list, application_closed_list, ineligible_list)))
        return {
            "summary": {
                "total_evaluated": total,
                "eligible_count": len(eligible_list),
                "needs_more_info_count": len(needs_more_info_list),
                "application_closed_count": len(application_closed_list),
                "ineligible_count": len(ineligible_list),
            },
            "citizen": {
                "full_name": profile.full_name,
                "state": profile.state,
                "occupation": profile.occupation,
                "calculated_age": profile.calculate_age(),
            },
            "eligible": eligible_list[:req.limit],
            "needs_more_information": needs_more_info_list[:req.limit],
            "application_closed": application_closed_list[:req.limit],
            "ineligible": ineligible_list[:req.limit],
        }
    except PyMongoError:
        raise HTTPException(status_code=503, detail="Database unavailable. Please retry.") from None


class CatalogueCandidate(BaseModel):
    model_config = {"str_strip_whitespace": True, "extra": "forbid"}
    kind: Literal["scheme", "document_service"]
    title: str = Field(min_length=2, max_length=300)
    state: str = Field(min_length=2, max_length=100)
    level: Literal["Central", "State"]
    categories: list[str] = Field(min_length=1, max_length=20)
    url: str = Field(max_length=2048)
    apply_link: str | None = Field(None, max_length=2048)
    description: str = Field(min_length=1, max_length=5000)
    eligibility: str = Field(min_length=1, max_length=10000)
    documents_required: str = Field(default="", max_length=5000)
    application_process: str = Field(default="", max_length=5000)
    benefits: str = Field(default="", max_length=5000)


@app.post("/admin/schemes/candidates", status_code=201)
def add_candidate(body: CatalogueCandidate, reviewer: ClerkUser = Depends(require_reviewer)):
    """Submit a source for review without giving it public visibility."""
    from scheme_updater_worker import build_scheme_doc
    if not official(body.url) or (body.apply_link is not None and not official(body.apply_link)):
        raise HTTPException(422, "Provide direct official URLs")
    if any(not category or len(category) > 100 for category in body.categories):
        raise HTTPException(422, "Check category names")
    candidate = build_scheme_doc(body.state, body.model_dump(exclude_none=True))
    if not candidate:
        raise HTTPException(422, "Invalid catalogue entry")
    now = datetime.now(timezone.utc)
    doc = dict(scheme_key=candidate.key, data=candidate.data, state=body.state,
               name=body.title, content_hash=candidate.content_hash, source_url=body.url,
               submitted_by=reviewer.clerk_user_id, published=False, revision=0,
               approval_status="pending_review", created_at=now, updated_at=now, last_seen_at=now)
    doc["structured_rules"] = _get_scheme_rules_from_doc(doc).model_dump(mode="json")
    try:
        result = schemes_collection.update_one({"scheme_key": candidate.key},
                                                {"$setOnInsert": {"_id": candidate.key, **doc}}, upsert=True)
    except DuplicateKeyError:
        raise HTTPException(409, "Candidate already exists") from None
    if result.matched_count:
        raise HTTPException(409, "Candidate already exists")
    return {"scheme_key": candidate.key, "published": False}


@app.get("/admin/schemes/pending-review", dependencies=[Depends(require_reviewer)])
def list_pending_review_schemes(
    limit: int = Query(50, ge=1, le=500),
    skip: int = Query(0, ge=0),
):
    """
    List schemes that require admin review (unapproved rules, unclear conditions,
    or extraction warnings).
    """
    try:
        query = {
            "$or": [
                {"approval_status": {"$in": ["pending_review", "needs_admin_review"]}},
                {"published": {"$exists": False}, "approval_status": {"$ne": "rejected"}},
                {"published": True, "evidence_unavailable": True},
                {"published": True, "evidence_conflict": True},
                {"published": True, "citations.valid_until": {"$lt": _today_ist().isoformat()}},
                {"structured_rules.approval_status": {"$in": ["pending_review", "needs_admin_review"]}},
            ]
        }
        cursor = (
            schemes_collection.find(
                query,
                {
                    "_id": 0,
                    "scheme_key": 1,
                    "name": 1,
                    "state": 1,
                    "approval_status": 1,
                    "structured_rules": 1,
                    "content_hash": 1,
                    "source_url": 1,
                    "original_eligibility_text": 1,
                    "data.kind": 1,
                    "data.title": 1,
                    "data.benefits": 1,
                    "data.eligibility": 1,
                    "data.documents_required": 1,
                },
            )
            .skip(skip)
            .limit(limit)
        )
        items = list(cursor)
        return {
            "total_pending": schemes_collection.count_documents(query),
            "schemes": items,
        }
    except PyMongoError:
        raise HTTPException(status_code=503, detail="Database unavailable. Please retry.") from None


@app.post("/admin/schemes/seed-rules", dependencies=[Depends(require_reviewer)])
def seed_structured_rules(limit: int = Query(200, ge=1, le=2000)):
    """
    Batch extract and populate structured eligibility rules for schemes in MongoDB
    that do not yet have structured rules.
    """
    try:
        query = {"structured_rules": {"$exists": False}}
        cursor = schemes_collection.find(query).limit(limit)
        docs = list(cursor)

        updated_count = 0
        ops: List[UpdateOne] = []

        for doc in docs:
            rules = _get_scheme_rules_from_doc(doc)
            ops.append(
                UpdateOne(
                    {"_id": doc["_id"], "structured_rules": {"$exists": False}},
                    {
                        "$set": {
                            "structured_rules": rules.model_dump(mode="json"),
                            "original_eligibility_text": rules.original_eligibility_text,
                            "original_documents_text": rules.original_documents_text,
                            "approval_status": rules.approval_status.value,
                            "published": False,
                            "application_status": rules.application_status.value,
                            "last_seen_at": datetime.now(timezone.utc),
                        }
                    },
                )
            )

        if ops:
            res = schemes_collection.bulk_write(ops, ordered=False)
            updated_count = res.modified_count

        return {
            "status": "success",
            "schemes_processed": len(docs),
            "schemes_updated": updated_count,
        }
    except PyMongoError:
        raise HTTPException(status_code=503, detail="Database unavailable. Please retry.") from None


@app.post("/admin/schemes/reprocess", dependencies=[Depends(require_reviewer)])
def reprocess_uncertain_schemes(limit: int = Query(100, ge=1, le=500)):
    """
    Re-extract uncertain/incomplete scheme rules using upgraded heuristics + local FLAN-T5 LLM.
    Preserves approval gates (never auto-approves uncertain rules).
    """
    try:
        query = {
            "is_active": {"$ne": False},
            "published": {"$ne": True},
            "$or": [
                {"approval_status": "needs_admin_review"},
                {"structured_rules.extraction_metadata.confidence_score": {"$lt": 0.7}},
                {"structured_rules": {"$exists": False}},
            ],
        }
        docs = list(schemes_collection.find(query, {"history": 0}).limit(limit))
        processed = improved = 0
        now = datetime.now(timezone.utc)
        ops: List[UpdateOne] = []
        for doc in docs:
            meta = (doc.get("structured_rules") or {}).get("extraction_metadata") or {}
            old_conf = float(meta.get("confidence_score") or 0.0)
            new_rules = StructuredRuleExtractor.reprocess_scheme_doc(
                doc,
                reason="admin_reprocess_incomplete",
            )
            processed += 1
            new_conf = float(
                new_rules.extraction_metadata.confidence_score
                if new_rules.extraction_metadata else 0.0
            )
            if new_rules.approval_status != ApprovalStatus.NEEDS_ADMIN_REVIEW or new_conf > old_conf:
                improved += 1
            ops.append(
                UpdateOne(
                    {"_id": doc["_id"], "published": {"$ne": True}},
                    {
                        "$set": {
                            "structured_rules": new_rules.model_dump(mode="json"),
                            "approval_status": new_rules.approval_status.value,
                            "application_start_date": new_rules.application_start_date,
                            "application_end_date": new_rules.application_end_date,
                            "official_expiry_date": new_rules.official_expiry_date,
                            "updated_at": now,
                        }
                    },
                )
            )
        if ops:
            schemes_collection.bulk_write(ops, ordered=False)
        return {
            "status": "success",
            "processed": processed,
            "improved": improved,
        }
    except PyMongoError:
        raise HTTPException(status_code=503, detail="Database unavailable. Please retry.") from None


@app.post("/admin/schemes/auto-publish", dependencies=[Depends(require_reviewer)])
def auto_publish_verified_schemes(limit: int = Query(0, ge=0, le=5000)):
    """
    Machine-validate pending schemes against live official HTTPS government sources
    and automatically publish only 100% semantically verified eligibility rules.
    """
    try:
        from auto_publisher import AutoRulePublisher
        return AutoRulePublisher(schemes_collection).run_batch(limit=limit)
    except PyMongoError:
        raise HTTPException(status_code=503, detail="Database unavailable. Please retry.") from None

@app.post("/admin/schemes/{scheme_key}/review")
def review(scheme_key: str, body: AdminReviewRequest, reviewer: ClerkUser = Depends(require_reviewer)):
    doc = schemes_collection.find_one({"scheme_key": scheme_key})
    if not doc:
        raise HTTPException(404, "Scheme not found")
    fields, event = prepare_review(doc, body, reviewer.clerk_user_id)
    return save_review(doc, fields, event)


def prepare_review(doc, body: AdminReviewRequest, actor: str):
    """Validate the decision against its exact source snapshot before changing MongoDB."""
    scheme_key = doc["scheme_key"]
    now = datetime.now(timezone.utc)
    try:
        rules = (StructuredSchemeRules.model_validate(body.structured_rules)
                 if body.structured_rules else _get_scheme_rules_from_doc(doc))
        if rules.scheme_key != scheme_key:
            raise ValueError("Wrong scheme")
        version = doc.get("revision", 0) + 1
        rules.rule_version = version
        rules.approval_status = {"approve": ApprovalStatus.APPROVED, "reject": ApprovalStatus.REJECTED,
                                 "withdraw": ApprovalStatus.REJECTED}.get(body.action, ApprovalStatus.NEEDS_ADMIN_REVIEW)
        approved = body.action == "approve"
        rules.approved_at = now if approved else None
        rules.approved_by = actor if approved else None
        rules.approval_notes = body.notes
        rules.is_active = body.action != "withdraw"
        if body.application_status:
            rules.application_status = ApplicationStatus(body.application_status)
        if body.official_expiry_date:
            rules.official_expiry_date = body.official_expiry_date
        for day in (rules.application_start_date, rules.application_end_date, rules.official_expiry_date):
            if day:
                date.fromisoformat(day)
        if rules.application_start_date and rules.application_end_date and rules.application_start_date > rules.application_end_date:
            raise ValueError("Invalid application period")
        rules.expiry_verified = bool(approved and rules.official_expiry_date)
        citations = collect(doc, rules, body.evidence) if approved else []
        if approved:
            rules.source_url = citations[0]["url"]
            rules.last_verified_at = now
    except Exception:
        raise HTTPException(422, "Review failed. Check rule IDs, dates, sources, versions and exact quotations.") from None

    event = {"action": body.action, "reviewer": actor, "at": now,
             "revision": version, "structured_rules": rules.model_dump(mode="json"), "citations": citations}
    fields = {"approval_status": rules.approval_status.value, "structured_rules": event["structured_rules"],
              "revision": version, "published": approved, "citations": citations,
              "is_active": rules.is_active, "application_status": rules.application_status.value,
              "official_expiry_date": rules.official_expiry_date, "updated_at": now,
              "evidence_conflict": False, "evidence_unavailable": False}
    if approved:
        fields.update(source_url=rules.source_url, published_at=now, last_verified_at=now)
    return fields, event


def save_review(doc, fields, event):
    # Compare-and-set guards against a scraper refresh or concurrent review during retrieval.
    result = schemes_collection.update_one(
        {"_id": doc["_id"], "revision": doc.get("revision"), "content_hash": doc.get("content_hash")},
        {"$set": fields, "$unset": {"listing": ""}, "$push": {"history": event}})
    if not result.matched_count:
        raise HTTPException(409, "Scheme changed during review. Review the current version.")
    return {"status": "success", "scheme_key": doc["scheme_key"], "revision": fields["revision"],
            "published": fields["published"]}


@app.get("/schemes/{scheme_key}/rules")
def scheme_rules(scheme_key: str):
    doc = lookup(scheme_key)
    rules = _get_scheme_rules_from_doc(doc)
    if not verified(doc, rules):
        raise HTTPException(409, "Current reviewed evidence unavailable")
    return rules.model_dump(mode="json", exclude={"approved_by", "approval_notes", "extraction_metadata"})


@app.get("/schemes/{scheme_key}")
def details(scheme_key: str):
    doc = lookup(scheme_key, include_listing=True)
    if doc.get("published") is not True:
        return {**directory_record(doc), "apply_links": [], "citations": [],
                "application_status": None, "deadline": None}
    rules = _get_scheme_rules_from_doc(doc)
    citations = verified(doc, rules)
    data = doc.get("data", {})
    links = [url for url in [data.get("apply_link"), *(data.get("apply_links") or [])]
             if isinstance(url, str) and official(url)] if citations else []
    return {"scheme_key": scheme_key, "name": doc.get("name"), "state": doc.get("state"),
            "authority": citations[0]["authority"] if citations else None, "citations": citations,
            "source_url": citations[0]["url"] if citations else None, "apply_links": links,
            "application_status": EligibilityEngine().evaluate(rules, CitizenProfile()).application_status if citations else None,
            "deadline": (rules.application_end_date or rules.official_expiry_date) if citations else None,
            "data": {k: data.get(k) for k in ("kind", "title", "description", "categories", "benefits", "level",
                                               "application_process", "eligibility", "exclusions") if citations}}


class Question(BaseModel):
    question: str = Field(min_length=2, max_length=500)
    history: Optional[list[dict[str, Any]]] = None
    language: Optional[str] = None


class AssistantChatRequest(BaseModel):
    message: str = Field(min_length=2, max_length=1000)
    history: Optional[list[dict[str, Any]]] = None
    language: Optional[str] = None
    state: Optional[str] = None


@app.post("/schemes/{scheme_key}/ask")
def ask(scheme_key: str, body: Question):
    from rag import answer_with_gemini

    doc = lookup(scheme_key)
    rules = _get_scheme_rules_from_doc(doc)
    citations = verified(doc, rules)
    data = doc.get("data") if isinstance(doc.get("data"), dict) else {}
    summary = str(data.get("description") or "").strip()[:500] or None

    return answer_with_gemini(
        body.question,
        citations,
        scheme_name=doc.get("name"),
        scheme_key=scheme_key,
        rule_version=rules.rule_version,
        scheme_summary=summary,
        history=body.history,
        language=body.language,
        fallback_fn=lambda: answer(
            body.question,
            citations,
            scheme_key=scheme_key,
            rule_version=rules.rule_version,
        ),
    )


def _safe_profile_context_for_ai(clerk_user_id: Optional[str]) -> Optional[dict[str, Any]]:
    """Build an anonymized eligibility summary with NO personal identifiers (no name, email, phone, Aadhaar, PAN, etc.)."""
    if not clerk_user_id:
        return None
    try:
        saved = UserProfileService.get_profile(clerk_user_id=clerk_user_id)
        if not saved:
            return None
        profile = UserProfileService.to_engine_profile(saved)
        allowed: dict[str, Any] = {
            "age": getattr(profile, "age", None),
            "gender": getattr(profile, "gender", None),
            "state": getattr(profile, "state", None),
            "occupation": getattr(profile, "occupation", None),
            "category": getattr(profile, "category", None),
            "annual_income": getattr(profile, "annual_income", None),
            "marital_status": getattr(profile, "marital_status", None),
            "education_level": getattr(profile, "education_level", None),
            "is_bpl": getattr(profile, "is_bpl", None),
            "is_student": getattr(profile, "is_student", None),
            "is_farmer": getattr(profile, "is_farmer", None),
            "is_disabled": getattr(profile, "is_disabled", None),
        }
        cleaned = {k: v for k, v in allowed.items() if v not in (None, "", [], {})}
        return cleaned or None
    except Exception:
        return None


@app.post("/assistant/chat")
def assistant_chat(
    body: AssistantChatRequest,
    user: Optional[ClerkUser] = Depends(get_optional_clerk_user),
):
    """General conversational SchemeSathi assistant grounded in published catalogue schemes."""
    from rag import chat_with_gemini, retrieve_relevant_schemes

    safe_profile = _safe_profile_context_for_ai(user.clerk_user_id if user else None)
    effective_state = body.state or (safe_profile.get("state") if safe_profile else None)
    top_schemes = retrieve_relevant_schemes(
        body.message,
        schemes_collection,
        public_filter(),
        state=effective_state,
        limit=8,
    )

    return chat_with_gemini(
        body.message,
        top_schemes,
        profile_context=safe_profile,
        history=body.history,
        language=body.language,
    )


def relevant(profile, include_unmet=False):
    query = public_filter()
    if profile.state:
        query["$or"] = [{"state": re.compile("^" + re.escape(profile.state) + "$", re.I)},
                        {"state": re.compile(r"^(all\s*india|national|central)$", re.I)},
                        {"data.level": re.compile("^central", re.I)}]
    for doc in schemes_collection.find(query, {"history": 0}).sort("published_at", -1):
        rules = _get_scheme_rules_from_doc(doc)
        result = guidance(doc, rules, profile)
        if result["citations"] and (include_unmet or result["status"] != "ineligible"):
            yield doc, rules, result


@app.get("/documents/checklist")
def checklist(user: ClerkUser = Depends(require_owner)):
    saved = UserProfileService.get_profile(clerk_user_id=user.clerk_user_id) or {}
    profile = UserProfileService.to_engine_profile(saved)
    items = {}
    for doc, _, result in relevant(profile):
        for entry in result["checklist"]:
            row = items.setdefault(entry["name"], {**entry, "schemes": []})
            row["schemes"].append({"name": doc["name"], "scheme_key": doc["scheme_key"]})
    return {"documents": list(items.values()), "available": profile.documents, "self_reported": True}


def alerts(saved):
    if not saved.get("reminders_enabled"):
        return [], []
    profile = UserProfileService.to_engine_profile(saved)
    today = _today_ist()
    read = saved.get("notifications_read_at")
    events, updates = [], []
    for key, day in (saved.get("reminder_dates") or {}).items():
        if day >= today.isoformat():
            events.append({"title": key, "subtitle": "Your reminder · " + day, "date": day})
    seen_deadlines = set()
    seen_starts = set()
    for doc, rules, result in relevant(profile, include_unmet=True):
        link = result["source_url"]
        title = doc.get("name") or doc["scheme_key"]
        published = doc.get("published_at")
        policy_changed = doc.get("policy_changed_at")
        diff_summary = doc.get("rule_diff_summary")
        if policy_changed and diff_summary and result["status"] != "ineligible":
            updates.append({
                "title": title,
                "message": f"Policy update: {diff_summary}",
                "category": "policy_change",
                "action_url": link,
                "scheme_slug": doc["scheme_key"],
                "timestamp": policy_changed.date().isoformat() if hasattr(policy_changed, "date") else str(policy_changed)[:10],
                "is_read": bool(read and hasattr(policy_changed, "tzinfo") and read >= policy_changed),
            })
        elif published and result["status"] != "ineligible":
            updates.append({"title": title, "message": "Reviewed catalogue update", "category": "new_scheme",
                            "action_url": link, "scheme_slug": doc["scheme_key"],
                            "timestamp": published.date().isoformat(), "is_read": bool(read and read >= published)})

        missing_mandatory = result.get("mandatory_documents_missing") or []
        missing_any = result.get("missing_documents") or []
        missing_docs_for_alert = missing_mandatory or missing_any
        if result["status"] != "ineligible" and missing_docs_for_alert:
            preview_docs = ", ".join(missing_docs_for_alert[:2])
            if len(missing_docs_for_alert) > 2:
                preview_docs += f" (+{len(missing_docs_for_alert) - 2} more)"
            profile_updated = saved.get("updated_at")
            updates.append({
                "title": title,
                "message": f"Missing documents: {preview_docs}",
                "category": "document_missing",
                "action_url": link,
                "scheme_slug": doc["scheme_key"],
                "timestamp": today.isoformat(),
                "is_read": bool(read and (profile_updated is None or read >= profile_updated)),
            })

        start_date = rules.application_start_date or doc.get("application_start_date")
        if start_date and start_date > today.isoformat() and result["status"] != "ineligible":
            s_key = (doc["scheme_key"], start_date)
            if s_key not in seen_starts:
                seen_starts.add(s_key)
                events.append({
                    "title": title,
                    "subtitle": f"{start_date} · Application window opens",
                    "milestone_date": start_date,
                    "action_url": link,
                    "scheme_slug": doc["scheme_key"],
                    "action_label": "View schedule",
                })

        deadline = rules.application_end_date or rules.official_expiry_date
        if deadline and deadline >= today.isoformat() and result["status"] != "ineligible":
            d_key = (doc["scheme_key"], deadline)
            if d_key not in seen_deadlines:
                seen_deadlines.add(d_key)
                events.append({
                    "title": title,
                    "subtitle": f"{deadline} · Application / validity deadline",
                    "milestone_date": deadline,
                    "action_url": link,
                    "scheme_slug": doc["scheme_key"],
                    "action_label": "View deadline",
                })
        if profile.dob and profile.calculate_age() is not None:
            for c in criteria(rules.root_group):
                if c.condition_type.value != "age" or c.min_value is None or profile.calculate_age() >= c.min_value:
                    continue
                # Clear dob during simulation so calculate_age() uses target milestone age.
                future = profile.model_copy(update={"age": int(c.min_value), "dob": None})
                if EligibilityEngine().evaluate(rules, future).status == EvaluationStatus.INELIGIBLE:
                    continue
                if not c.min_value.is_integer():
                    continue
                dob = profile.birth_date()
                if not dob or dob.year + int(c.min_value) > 9999:
                    continue
                try:
                    milestone = dob.replace(year=dob.year + int(c.min_value))
                except ValueError:
                    # Leap day. Avoid guessing the applicable legal anniversary.
                    continue
                end = rules.application_end_date or rules.official_expiry_date
                if end and end < milestone.isoformat():
                    continue
                events.append({"title": title, "subtitle": milestone.isoformat() + " · " + c.description,
                               "milestone_date": milestone.isoformat(), "action_url": link,
                               "scheme_slug": doc["scheme_key"], "action_label": "Read rule"})
    return sorted(events, key=lambda row: row.get("date") or row["milestone_date"]), updates


@app.get("/upcoming-milestones")
def milestones(user: ClerkUser = Depends(require_owner)):
    return {"milestones": alerts(UserProfileService.get_profile(clerk_user_id=user.clerk_user_id) or {})[0]}


@app.get("/notifications")
def notifications(user: ClerkUser = Depends(require_owner)):
    saved = UserProfileService.get_profile(clerk_user_id=user.clerk_user_id) or {}
    events, updates = alerts(saved)
    read = saved.get("notifications_read_at")
    profile_updated = saved.get("updated_at")
    events_already_read = bool(read and (profile_updated is None or read >= profile_updated))
    dynamic_rows = [dict(e, message=e["subtitle"], category="document",
                         is_read=events_already_read) for e in events] + updates[:50]

    persisted_rows: List[Dict[str, Any]] = []
    if saved.get("reminders_enabled"):
        try:
            persisted_rows = list(
                notifications_collection.find(
                    {"clerk_user_id": user.clerk_user_id},
                    {"_id": 0, "dedup_key": 0, "clerk_user_id": 0, "created_at": 0},
                ).sort("timestamp", -1).limit(50)
            )
            if read:
                for p in persisted_rows:
                    p["is_read"] = bool(p.get("is_read") or (profile_updated is None or read >= profile_updated))
        except PyMongoError:
            persisted_rows = []

    seen = {(r.get("scheme_slug"), r.get("category"), r.get("message")) for r in persisted_rows}
    merged = list(persisted_rows)
    for r in dynamic_rows:
        sig = (r.get("scheme_slug"), r.get("category"), r.get("message"))
        if sig not in seen:
            seen.add(sig)
            merged.append(r)

    return {"notifications": merged, "total": len(merged),
            "unread_count": sum(not e.get("is_read") for e in merged)}


@app.post("/documents/preview")
def preview(profile: CitizenProfile):
    """Unsaved form answers never enter a shared index or collection."""
    return {"documents": sorted({item["name"] for _, _, result in relevant(profile)
                                 for item in result["checklist"]})}


class TranslateRequest(BaseModel):
    texts: list[str]
    target_language: str


@app.post("/translate")
def translate_batch(req: TranslateRequest):
    """Translate a batch of scheme strings into the requested language using Gemini with caching."""
    from rag.gemini_assistant import translate_texts

    clean_texts = [str(t) for t in (req.texts or [])[:120] if isinstance(t, str)]
    translations = translate_texts(clean_texts, req.target_language)
    return {
        "target_language": req.target_language,
        "translations": translations,
    }
