"""Review snapshots. Retrieval uses only the published scheme's own passages."""
import hashlib
import io
import json
import os
import re
from collections import OrderedDict
from datetime import date, datetime, timezone
from functools import lru_cache
from threading import Lock
from urllib.parse import urlsplit

import ssl
from urllib.request import HTTPRedirectHandler, HTTPSHandler, ProxyHandler, Request, build_opener

import truststore
from bs4 import BeautifulSoup
from pydantic import BaseModel, Field

from eligibility_engine import ApprovalStatus, EligibilityEngine, EvaluationStatus


class Passage(BaseModel):
    url: str = Field(max_length=2048)
    title: str = Field(min_length=1, max_length=250)
    authority: str = Field(min_length=1, max_length=250)
    reference: str = Field(min_length=1, max_length=150)
    section: str = Field(min_length=1, max_length=200)
    page: int | None = Field(None, ge=1)
    quote: str = Field(min_length=10, max_length=2000)
    effective: date | None = None
    valid_until: date
    rule_ids: list[str] = Field(default_factory=list)
    documents: list[str] = Field(default_factory=list)


def official(url):
    if not isinstance(url, str):
        return False
    try:
        u = urlsplit(url)
        return bool(u.scheme == "https" and not u.username and not u.password
                    and u.port in (None, 443) and "\\" not in url
                    and re.fullmatch(r"(?:[a-z0-9-]+\.)+(?:gov|nic)\.in", u.hostname or ""))
    except (ValueError, TypeError):
        return False


class _DirectOnly(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def text_of(url):
    """Use the system trust store, including intermediate CA discovery on Windows."""
    if not official(url):
        raise ValueError("Use a direct HTTPS government source")
    context = truststore.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    opener = build_opener(ProxyHandler({}), _DirectOnly(), HTTPSHandler(context=context))
    request = Request(url, headers={"User-Agent": "SchemeSathi/1.0 (official scheme catalogue verification)"})
    with opener.open(request, timeout=15) as response:
        if response.status != 200:
            raise ValueError("Source unavailable")
        content = response.read(8_000_001)
        if len(content) > 8_000_000:
            raise ValueError("Source too large")
    if content.startswith(b"%PDF"):
        from pypdf import PdfReader
        pdf = PdfReader(io.BytesIO(content))
        if len(pdf.pages) > 200:
            raise ValueError("Document too long")
        return {n: page.extract_text() for n, page in enumerate(pdf.pages, 1)}
    soup = BeautifulSoup(content, "html.parser")
    text = soup.get_text(" ", strip=True)
    if urlsplit(url).hostname in {"pib.gov.in", "www.pib.gov.in"}:
        # PIB appends a dynamic counter and site timestamp after the release.
        text = re.split(r"(?:Visitor Counter|आगंतुक पटल)\s*:", text, maxsplit=1, flags=re.I)[0].rstrip()
    return {None: text}


def criteria(group):
    yield from group.conditions
    for child in group.subgroups:
        yield from criteria(child)


def validate_coverage(rules, passages):
    ids = [c.rule_id for c in criteria(rules.root_group)]
    docs = {d.doc_name for d in rules.required_documents}
    if any((c.min_value is not None and c.max_value is not None and c.min_value > c.max_value)
           or (c.min_date and c.max_date and c.min_date > c.max_date)
           or set(c.allowed_values or []) & set(c.excluded_values or []) for c in criteria(rules.root_group)):
        raise ValueError("Contradictory rule constraints")
    if not ids or len(ids) != len(set(ids)) or any(not c.is_clear for c in criteria(rules.root_group)):
        raise ValueError("Review all conditions and assign unique rule IDs")
    if set(ids) != {key for p in passages for key in p.rule_ids} or docs != {
            key for p in passages for key in p.documents}:
        raise ValueError("Provide evidence for every rule and required document")
    versions = {}
    for p in passages:
        if not official(p.url) or len(p.quote.strip()) < 10 or not all(x.strip() for x in (p.section, p.title, p.authority, p.reference)):
            raise ValueError("Invalid source")
        if p.valid_until < date.today() or (p.effective and p.effective > date.today()):
            raise ValueError("Evidence outside its effective period")
        for key in [*p.rule_ids, *p.documents, p.url]:
            if versions.setdefault(key, p.reference) != p.reference:
                raise ValueError("Conflicting evidence versions")
    for d in rules.required_documents:
        if d.guidance_url and not official(d.guidance_url):
            raise ValueError("Invalid document guidance URL")


def _extract_numeric_magnitudes(text: str) -> set[float]:
    vals: set[float] = set()
    clean = (text or "").replace(",", "")
    for m in re.finditer(r"(\d+(?:\.\d+)?)\s*(lakh|lac|crore)?", clean, re.I):
        try:
            num = float(m.group(1))
        except ValueError:
            continue
        unit = (m.group(2) or "").lower()
        if unit in ("lakh", "lac"):
            vals.add(round(num * 100000.0, 2))
        elif unit == "crore":
            vals.add(round(num * 10000000.0, 2))
        else:
            vals.add(round(num, 2))
    return vals


def verify_rule_against_passage(criterion, quote: str) -> tuple[bool, str]:
    """Semantic check ensuring a machine-extracted Criterion is faithfully entailed by quote."""
    q = " ".join((quote or "").split())
    qf = q.casefold()
    if len(q) < 10:
        return False, "Quotation too short"
    ctype = criterion.condition_type.value
    nums = _extract_numeric_magnitudes(q)

    if criterion.min_value is not None:
        target = round(float(criterion.min_value), 2)
        if not any(abs(v - target) <= 0.01 for v in nums):
            return False, f"min_value {criterion.min_value} not grounded in quotation"
        if criterion.min_exclusive and not re.search(r"\b(?:above|more\s+than|greater\s+than|over|exceeding)\b", qf):
            return False, "Strict lower bound lacks exclusive wording in quotation"

    if criterion.max_value is not None:
        target = round(float(criterion.max_value), 2)
        if not any(abs(v - target) <= 0.01 for v in nums):
            return False, f"max_value {criterion.max_value} not grounded in quotation"
        if criterion.max_exclusive and not re.search(r"\b(?:below|less\s+than|under)\b", qf):
            return False, "Strict upper bound lacks exclusive wording in quotation"
        if re.search(r"\b(?:minimum|at\s+least)\s+" + str(int(target)) if target.is_integer() else "", qf):
            # Reject inverted upper/lower bounds unless range ("between X and Y") is stated
            if not re.search(r"\b(?:between|to|-|up\s*to|maximum|below|less\s+than|not\s+exceed)\b", qf):
                return False, "Upper bound conflicts with minimum wording in quotation"

    if ctype == "gender" and criterion.allowed_values == ["Female"]:
        if re.search(r"\b(?:men\s+and\s+women|both\s+male\s+and\s+female|all\s+genders?)\b", qf):
            return False, "Gender restriction contradicted by inclusive wording"
        if not re.search(r"\b(?:women|woman|female|girl|girls|widow|kanya|kalyani|mahila)\b", qf):
            return False, "Women/girl criterion not stated in quotation"

    if ctype == "state" and criterion.allowed_values:
        if not any(v.casefold() in qf for v in criterion.allowed_values):
            return False, f"State {criterion.allowed_values} absent from quotation"

    if ctype == "category" and criterion.allowed_values:
        tokens = []
        for v in criterion.allowed_values:
            vf = v.casefold()
            tokens.append(vf)
            if vf == "sc":
                tokens.append("scheduled caste")
            elif vf == "st":
                tokens.append("scheduled tribe")
            elif vf == "obc":
                tokens.append("other backward")
            elif vf == "ews":
                tokens.append("economically weaker")
        if not any(t in qf for t in tokens):
            return False, f"Social category {criterion.allowed_values} absent from quotation"

    if ctype == "occupation" and criterion.allowed_values:
        occ_syns = {
            "student": ("student", "students", "scholarship", "vidyarthi", "enrol", "school", "college", "course"),
            "farmer": ("farmer", "farmers", "cultivator", "kisan", "krishak", "agriculture", "agricultural", "landholding"),
            "worker": ("worker", "labour", "labor", "shramik", "karmakaar", "unorganised", "unorganized", "construction"),
        }
        matched = False
        for v in criterion.allowed_values:
            vf = v.casefold()
            if vf in qf:
                matched = True
                break
            for group_words in occ_syns.values():
                if any(w in vf for w in group_words) and any(re.search(r"\b" + re.escape(w), qf) for w in group_words):
                    matched = True
                    break
            if matched:
                break
        if not matched:
            return False, f"Occupation {criterion.allowed_values} absent from quotation"

    if criterion.excluded_values and "income_tax" in criterion.field_name:
        if not re.search(r"tax", qf):
            return False, "Income tax exclusion absent from quotation"
    if criterion.excluded_values and "govt_employee" in criterion.field_name:
        if not re.search(r"government|govt|public\s+sector", qf):
            return False, "Government employee exclusion absent from quotation"

    if ctype == "disability":
        if not re.search(r"\b(?:disab\w*|divyang|pwd|udid|handicap\w*|impair\w*)\b", qf):
            return False, "Disability condition absent from quotation"

    if ctype == "community" and criterion.allowed_values:
        if not any(v.casefold() in qf for v in criterion.allowed_values):
            return False, f"Community {criterion.allowed_values} absent from quotation"

    if ctype == "education" and criterion.allowed_values:
        # Strict tier-to-synonyms mapping: a Graduate requirement must NEVER match a 'school' quote.
        tier_syns = (
            (("10th", "class 10", "matric", "ssc"), ("10th", "matriculation", "matric", "ssc", "class 10", "secondary examination")),
            (("12th", "class 12", "higher secondary", "senior secondary", "hsc", "intermediate"), ("12th", "10+2", "higher secondary", "senior secondary", "hsc", "intermediate", "class 12")),
            (("diploma", "iti", "polytechnic"), ("diploma", "iti", "polytechnic")),
            (("postgraduate", "post graduate", "master"), ("postgraduate", "post graduate", "post-graduate", "master", "m.a", "m.sc", "m.com", "m.tech")),
            (("graduate", "bachelor", "undergraduate", "degree"), ("graduate", "graduation", "bachelor", "undergraduate", "b.a", "b.sc", "b.com", "b.tech", "degree")),
            (("vedic", "veda"), ("vedic", "veda", "pathasala")),
        )
        matched_edu = False
        for v in criterion.allowed_values:
            vf = v.casefold().strip()
            if vf in qf:
                matched_edu = True
                break
            matched_tier = False
            for keys, syns in tier_syns:
                if any(k in vf for k in keys):
                    matched_tier = True
                    if any(re.search(r"\b" + re.escape(s) + r"\b", qf) for s in syns):
                        matched_edu = True
                    break
            if matched_edu:
                break
            if not matched_tier:
                words = [w for w in re.findall(r"[a-z0-9]{3,}", vf) if w not in {"pass", "course", "study", "full", "time"}]
                if words and all(w in qf for w in words):
                    matched_edu = True
                    break
        if not matched_edu:
            return False, f"Education requirement {criterion.allowed_values} absent from quotation"

    if ctype == "date":
        if not re.search(r"\b(?:20\d{2}[-/]\d{1,2}[-/]\d{1,2}|\d{1,2}[-/]\d{1,2}[-/]20\d{2}|january|february|march|april|may|june|july|august|september|october|november|december)\b", qf):
            return False, "Date boundary absent from quotation"

    if ctype in ("custom", "documents"):
        domain_terms = [
            t for t in re.findall(r"[a-z]{3,}", f"{criterion.field_name} {criterion.description}".casefold())
            if t not in {"the", "and", "for", "with", "must", "not", "are", "you", "applicant", "member", "status", "hold", "valid"}
        ]
        vals = [str(v).casefold() for v in (*(criterion.allowed_values or []), *(criterion.excluded_values or []))]
        has_domain = any(t in qf for t in domain_terms) or any(len(v) >= 3 and v in qf for v in vals if v not in ("yes", "true", "false"))
        if not has_domain:
            return False, f"Custom/document condition '{criterion.field_name}' not grounded in quotation"

    return True, "ok"


def detect_omitted_conditions(rules, source_text: str) -> list[str]:
    """Detect mandatory conditions or exceptions in official text missing from extracted rules."""
    sf = " ".join((source_text or "").split()).casefold()
    if not sf:
        return []
    all_c = list(criteria(rules.root_group))
    ctypes = {c.condition_type.value for c in all_c}
    fields = {c.field_name for c in all_c}
    combined_rule_text = " ".join(
        f"{c.field_name} {c.description} {' '.join(str(v) for v in (c.allowed_values or []))} {' '.join(str(v) for v in (c.excluded_values or []))}".casefold()
        for c in all_c
    )
    omitted: list[str] = []

    if "age" not in ctypes and re.search(r"\b(?:aged?\s*(?:between|above|below|under|up\s*to|\d{1,2}\s*(?:to|-)\s*\d{1,2})|minimum\s+age|maximum\s+age|years?\s+(?:of\s+age|or\s+(?:above|older)))\b", sf):
        omitted.append("omitted_condition: Source text states an age limit missing from extracted rules")
    if "income" not in ctypes and re.search(r"\b(?:annual\s*(?:family\s*)?income|income\s*(?:limit|ceiling|not\s*exceed|below|up\s*to)|income\s+less\s+than)\b", sf):
        omitted.append("omitted_condition: Source text states an income limit missing from extracted rules")
    if "disability" not in ctypes and re.search(r"\b(?:minimum\s+\d{2}\s*%\s*disab|divyang|benchmark\s+disabilit|\bpwd\s+(?:certificate|status)\b)\b", sf):
        omitted.append("omitted_condition: Source text states a disability condition missing from extracted rules")
    if not any(c.excluded_values for c in all_c) and re.search(r"\b(?:income[-\s]*tax\s*pay(?:er|ee)|government\s+employees?\s+(?:are\s+)?(?:not\s+eligible|excluded)|institutional\s+land\s*holders?\s+(?:are\s+)?excluded|not\s+(?:be\s+)?eligible\s+if)\b", sf):
        omitted.append("omitted_condition: Source text states an exclusion rule missing from extracted rules")
    if "category" not in ctypes and "social_category" not in fields and re.search(r"\b(?:(?:exclusively|only|meant)\s+for\s+(?:sc|st|obc|ews|scheduled\s+caste|scheduled\s+tribe)|(?:sc|st|obc)\s+(?:category\s+)?(?:students?|applicants?|candidates?)\s+only)\b", sf):
        omitted.append("omitted_condition: Source text restricts social category missing from extracted rules")
    if "gender" not in ctypes and re.search(r"\b(?:(?:exclusively|only)\s+for\s+(?:women|woman|female|girl|girls)|female\s+(?:applicants?|students?|candidates?)\s+only)\b", sf):
        omitted.append("omitted_condition: Source text restricts gender missing from extracted rules")
    if "education" not in ctypes and re.search(r"\b(?:(?:passed|completed|minimum)\s+(?:10th|class\s*10|matric(?:ulation)?|12th|class\s*12|10\+2|diploma|iti|graduate|graduation|bachelor|post\s*graduate|postgraduate)|(?:graduate|postgraduate|12th\s*pass|10th\s*pass)\s+(?:degree\s+)?holders?)\b", sf):
        omitted.append("omitted_condition: Source text requires an educational qualification missing from extracted rules")
    if re.search(r"\b(?:widows?|divorced|destitute|abandoned\s+women)\b", sf) and not any(k in combined_rule_text for k in ("marital", "widow", "divorced")):
        omitted.append("omitted_condition: Source text specifies widow/marital condition missing from extracted rules")
    if re.search(r"\b(?:up\s+to|maximum|at\s+least|own(?:ing)?)\s+\d+(?:\.\d+)?\s*(?:hectares?|acres?)\b", sf) and not any(k in combined_rule_text for k in ("land", "hectare", "acre")):
        omitted.append("omitted_condition: Source text specifies a landholding threshold missing from extracted rules")
    if re.search(r"\b(?:minimum|at\s+least)\s+\d{2,3}\s*%\s*(?:marks|aggregate|attendance|score)\b", sf) and not any(k in combined_rule_text for k in ("marks", "attendance", "score", "aggregate")):
        omitted.append("omitted_condition: Source text specifies a minimum marks/attendance requirement missing from extracted rules")
    return omitted


def verify_scheme_rules_semantically(rules, passages, source_text: str | None = None) -> tuple[bool, list[str]]:
    """Run structural, semantic entailment, and omitted-condition verification."""
    errors: list[str] = []
    try:
        validate_coverage(rules, passages)
    except ValueError as exc:
        return False, [str(exc)]

    by_rule_id: dict[str, list] = {}
    for p in passages:
        for rid in p.rule_ids:
            by_rule_id.setdefault(rid, []).append(p)

    for c in criteria(rules.root_group):
        ps = by_rule_id.get(c.rule_id) or []
        if not ps:
            errors.append(f"No passage covers rule {c.rule_id}")
            continue
        ok_any = False
        last_reason = "No matching passage"
        for p in ps:
            ok, reason = verify_rule_against_passage(c, p.quote)
            if ok:
                ok_any = True
                break
            last_reason = reason
        if not ok_any:
            errors.append(f"{c.rule_id}: {last_reason}")

    combined_source = source_text if source_text is not None else " ".join(p.quote for p in passages)
    errors.extend(detect_omitted_conditions(rules, combined_source))

    return len(errors) == 0, errors


def collect(doc, rules, passages):
    validate_coverage(rules, passages)
    sources = {}
    citations = []
    for p in passages:
        if p.url not in sources:
            sources[p.url] = text_of(p.url)
        page = sources[p.url].get(p.page, "")
        if " ".join(p.quote.split()) not in " ".join(page.split()):
            raise ValueError("The quoted text is absent from the specified page")
        citations.append(dict(p.model_dump(mode="json"), scheme_key=doc["scheme_key"],
                              state=doc.get("state"), rule_version=rules.rule_version,
                              content_hash=doc.get("content_hash"),
                              retrieved_at=datetime.now(timezone.utc).isoformat(),
                              page_hash=hashlib.sha256(page.encode()).hexdigest()))
    return citations


def verified(doc, rules):
    citations = doc.get("citations", [])
    try:
        if (not doc.get("published") or not citations or rules.approval_status != ApprovalStatus.APPROVED
                or rules.scheme_key != doc["scheme_key"] or doc.get("evidence_conflict")
                or doc.get("evidence_unavailable") or doc.get("approval_status") != "approved"):
            return []
        for c in citations:
            if (c["scheme_key"] != rules.scheme_key or c["rule_version"] != rules.rule_version
                    or c["state"] != doc.get("state") or c["content_hash"] != doc.get("content_hash")
                    or not c["page_hash"] or not c["retrieved_at"]):
                return []
        validate_coverage(rules, [Passage.model_validate(c) for c in citations])
        return citations
    except (ValueError, TypeError, KeyError):
        return []


def guidance(doc, rules, profile):
    engine = EligibilityEngine()
    citations = verified(doc, rules)
    # Versioned, scheme-specific follow-ups must never leak into other checks.
    prefix = f"{rules.scheme_key}:{rules.rule_version}:"
    local_answers = {key[len(prefix):]: value for key, value in profile.scheme_answers.items()
                     if key.startswith(prefix) and value is not None}
    if local_answers:
        profile = profile.model_copy(update={"scheme_answers": {**local_answers, **profile.scheme_answers}})
    result = engine.evaluate(rules, profile).model_dump(mode="json")
    result["citations"] = citations
    result["rule_version"] = rules.rule_version
    result["source_url"] = citations[0]["url"] if citations else None
    result["checklist"] = []
    result["criteria"] = []
    if not citations or result["status"] == EvaluationStatus.NEEDS_ADMIN_REVIEW:
        result.update(status="needs_more_information", original_eligibility_text=None, citations=[], source_url=None, match_percentage=0, is_application_open=False,
                      passed_conditions=[], failed_conditions=[], missing_information=[],
                      available_documents=[], missing_documents=[], mandatory_documents_missing=[],
                      explanation="Current reviewed official evidence is unavailable. Eligibility is uncertain.")
        return result
    for rule in criteria(rules.root_group):
        status, _, _, _ = engine._evaluate_criterion(rule, profile)
        result["criteria"].append(dict(rule_id=rule.rule_id, description=rule.description,
                                       status=status.value, mandatory=rule.is_mandatory,
                                       can_save_answer=rule.condition_type.value in ("custom", "date", "documents")
                                       and rule.field_name not in type(profile).model_fields,
                                       references=[i for i, p in enumerate(citations, 1) if rule.rule_id in p["rule_ids"]]))
    for d in rules.required_documents:
        result["checklist"].append(dict(name=d.doc_name, available=d.doc_name in result["available_documents"],
                                        guidance_url=d.guidance_url, description=d.description,
                                        required_at_application=d.mandatory_at_application))
    return result


@lru_cache(maxsize=1)
def load_model(folder):
    from transformers import AutoModelForSeq2SeqLM, AutoTokenizer
    options = dict(local_files_only=True, trust_remote_code=False)
    return (AutoTokenizer.from_pretrained(folder, **options),
            AutoModelForSeq2SeqLM.from_pretrained(folder, use_safetensors=True, **options).eval())


@lru_cache(maxsize=1)
def load_embedding_model(folder):
    from sentence_transformers import SentenceTransformer
    return SentenceTransformer(folder, local_files_only=True, trust_remote_code=False)


_inference = Lock()
_STOP_WORDS = {
    "a", "an", "and", "are", "as", "at", "be", "by", "can", "do", "does",
    "for", "from", "get", "have", "how", "i", "in", "is", "it", "me", "my",
    "of", "on", "or", "the", "this", "to", "what", "when", "where", "which", "who",
    # Common Hindi/Marathi/Indic stopwords
    "का", "की", "के", "को", "में", "से", "है", "हैं", "होता", "होती", "क्या", "कब", "कितना", "कितनी",
    "आहे", "आहेत", "काय", "कसे", "কি", "হয়", "છે", "શું", "என்ன", "எப்படி",
}

# Multilingual (English + Hindi + Marathi + Bengali + Gujarati + Tamil) civic concept lexicon
# Used for local zero-external-API passage retrieval without network calls.
_CIVIC_CONCEPTS: dict[str, set[str]] = {
    "farmer": {
        "farmer", "farmers", "farming", "agriculture", "agricultural", "kisan", "krishi", "krishak",
        "cultivator", "crop", "land", "holding", "khatauni", "किसान", "किसानों", "कृषि",
        "कृषक", "खेती", "भूमि", "शेतकरी", "शेती", "কৃষক", "কৃষি", "ખેડૂત", "ખેતી", "விவசாயி", "விவசாயிகள்", "விவசாய", "வேளாண்",
    },
    "income": {
        "income", "salary", "earning", "earnings", "wage", "wages",
        "lakh", "crore", "annual", "monthly", "ceiling", "threshold", "limit", "bpl",
        "आय", "आमदनी", "वार्षिक", "मासिक", "उत्पन्न", "आर्थिक", "मर्यादा", "আয়", "বার্ষিক", "આવક", "વાર્ષિક", "வருமானம்",
    },
    "age": {
        "age", "aged", "years", "year", "yrs", "birthday", "dob", "birth", "minimum", "maximum",
        "older", "younger", "entry", "आयु", "उम्र", "वर्ष", "साल", "वय", "বয়স", "ઉંમર", "வயது",
    },
    "document": {
        "document", "documents", "certificate", "certificates", "card", "id", "proof", "record",
        "records", "aadhaar", "pan", "ration", "domicile", "caste", "marksheet", "passbook",
        "दस्तावेज", "दस्तावेज़", "प्रमाण", "प्रमाणपत्र", "कागज", "कागदपत्रे", "নথি", "সনদ", "દસ્તાવેજ", "પ્રમાણપત્ર", "ஆவணம்", "சான்றிதழ்",
    },
    "student": {
        "student", "students", "scholarship", "education", "study", "school", "college",
        "university", "course", "enrolment", "enrolled", "institution", "merit", "tuition",
        "छात्र", "छात्रों", "छात्रवृत्ति", "विद्यार्थी", "शिक्षा", "पढ़ाई", "शिष्यवृत्ती", "শিক্ষার্থী", "বৃত্তি", "વિદ્યાર્થી", "શિષ્યવૃત્તિ", "மாணவர்", "கல்வி",
    },
    "disability": {
        "disability", "disabled", "pwd", "divyang", "udid", "handicapped", "percentage", "blind",
        "दिव्यांग", "विकलांग", "अपंग", "प्रतिবন্ধী", "প্রতিবন্ধী", "દિવ્યાંગ", "மாற்றுத்திறனாளி",
    },
    "women": {
        "woman", "women", "female", "girl", "girls", "widow", "maternity", "pregnant", "lady",
        "महिला", "महिलाओं", "बालिका", "स्त्री", "विधवा", "নারী", "মহিলা", "મહિલા", "સ્ત્રી", "பெண்", "மகளிர்",
    },
    "benefit": {
        "benefit", "benefits", "amount", "assistance", "aid", "grant", "stipend", "pension",
        "subsidy", "loan", "fellowship", "receive", "rs", "inr", "लाभ", "सहायता", "अनुदान", "पेंशन", "छात्रवृत्ति",
        "मदत", "पेन्शन", "সুবিধা", "সাহায্য", "પેશન", "સહાય", "લાભ", "உதவி", "நலன்", "राशि",
    },
    "deadline": {
        "deadline", "last", "closing", "closes", "close", "expire", "expires", "expiry", "valid", "validity",
        "due", "schedule", "window", "अंतिम", "तिथि", "तारीख", "मियाद", "शेवटची", "मुदत", "শেষ", "তারিখ", "અંતિમ", "તારીખ", "கடைசி", "தேதி",
    },
    "state": {
        "state", "states", "resident", "residency", "domicile", "district", "region", "central", "india",
        "राज्य", "निवासी", "रहवासी", "राज्याचे", "রহিবাসী", "রাজ্য", "રાજ્ય", "માநிலம்", "மாநிலம்",
    },
    "exclusions": {
        "exclude", "excluded", "exclusion", "exclusions", "ineligible", "disqualify", "disqualified",
        "reject", "rejected", "rejection", "barred", "prohibited", "taxpayer", "except",
        "अपात्र", "वर्जित", "बाहर", "अयोग्य", "बाद", "বাদ", "નહીં", "தகுதியற்ற",
    },
    "apply": {
        "apply", "application", "enroll", "enrol", "enrolment", "register", "registration",
        "portal", "online", "offline", "process", "procedure", "steps", "submit", "csc",
        "आवेदन", "पंजीकरण", "प्रक्रिया", "अर्ज", "আবেদন", "અરજી", "விண்ணப்பம்", "விண்ணப்பிக்க", "விண்ணப்பி", "ஆன்லைன்",
    },
    "eligibility": {
        "eligible", "eligibility", "qualify", "criteria", "condition", "conditions", "resident",
        "domicile", "unorganised", "unorganized", "worker", "पात्र", "पात्रता", "योग्य", "शर्त",
        "যোগ্য", "પાત્રતા", "தகுதி",
    },
}

_INTENT_RULES: tuple[tuple[str, re.Pattern[str]], ...] = (
    ("deadline", re.compile(
        r"(deadline|last\s*date|closing\s*date|due\s*date|valid(?:ity)?\s*(?:till|until)?|expire|when\s+(?:does|will).*(?:close|end|expire)|"
        r"अंतिम\s*तिथि|अंतिम\s*तारीख|शेवटची\s*तारीख|मुदत|শেষ\s*তারিখ|અંતિમ\s*તારીખ|கடைசி\s*தேதி)", re.I)),
    ("exclusions", re.compile(
        r"(exclu(?:de|ded|sion|sions)|ineligible|disqualif|not\s+eligible|who\s+cannot|reject(?:ed|ion)?|"
        r"अपात्र|वर्जित|बाहर|अयोग्य|তகுதியற்ற|தகுதியற்ற|નહીં|বাদ)", re.I)),
    ("documents", re.compile(
        r"(document|documents|certificate|paperwork|papers|id\s*proof|passbook|marksheet|which\s+card|"
        r"दस्तावेज|दस्तावेज़|प्रमाणपत्र|कागदपत्रे|নথি|সনদ|દસ્તાવેજ|પ્રમાણપત્ર|ஆவணம்|சான்றிதழ்)", re.I)),
    ("income", re.compile(
        r"(income|salary|earning|annual\s*limit|income\s*limit|income\s*ceiling|\bbpl\b|"
        r"(?<![\u0900-\u097F])आय(?![\u0900-\u097F])|आमदनी|उत्पन्न|(?<![\u0980-\u09FF])আয়(?![\u0980-\u09FF])|આવક|வருமானம்)", re.I)),
    ("age", re.compile(
        r"(\bage\b|minimum\s*age|maximum\s*age|how\s*old|years\s*old|birth|"
        r"आयु|उम्र|(?<![\u0900-\u097F])वय(?![\u0900-\u097F])|বয়স|ઉંમર|வயது)", re.I)),
    ("state", re.compile(
        r"(which\s*state|\bstate\b|domicile|resident\s*of|where\s+is\s+(?:it|this)\s+available|"
        r"राज्य|निवासी|राज्याचे|রাজ্য|રાજ્ય|மாநிலம்)", re.I)),
    ("process", re.compile(
        r"(how\s+to\s+apply|application\s*process|procedure|steps\s+to\s+apply|where\s+to\s+apply|\bportal\b|"
        r"कैसे\s*आवेदन|प्रक्रिया|अर्ज\s*कसा|আবেদন\s*প্রক্রিয়া|અરજી\s*પ્રક્રિયા|"
        r"எப்படி\s*விண்ணப்ப|விண்ணப்பம்.*எப்படி|ஆன்லைன்\s*விண்ணப்பம்|விண்ணப்பிக்க\s*எப்படி)", re.I)),
    ("benefit", re.compile(
        r"(benefit|benefits|how\s*much|amount|money|assistance|stipend|pension|grant|subsidy|fellowship|scholarships?\s*amount|"
        r"कितना\s*लाभ|लाभ|राशि|सहायता|पेंशन|मदत|সুবিধা|সাহায্য|લાભ|સહાય|உதவி|நலன்)", re.I)),
    ("eligibility", re.compile(
        r"(eligib|qualify|criteria|condition|who\s+can\s+apply|"
        r"पात्र|पात्रता|योग्य|যোগ্য|પાત્રતા|தகுதி)", re.I)),
)

_INTENT_EVIDENCE_PATTERNS: dict[str, re.Pattern[str]] = {
    "deadline": re.compile(
        r"(deadline|last\s*date|closing\s*date|due\s*date|valid\s*(?:till|until|up\s*to)|close[sd]?\s*(?:on|by)|"
        r"expire[sd]?|application\s*window|schedule|cut[-\s]?off|"
        r"\b\d{1,2}[/-]\d{1,2}[/-]\d{2,4}\b|\b\d{4}-\d{2}-\d{2}\b|"
        r"\b(?:january|february|march|april|may|june|july|august|september|october|november|december)\s+\d{1,2}|\d{1,2}\s+(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)|"
        r"अंतिम\s*तिथि|तारीख|शेवटची|मुदत|শেষ\s*তারিখ|અંતિમ\s*તારીખ|கடைசி\s*தேதி)", re.I),
    "exclusions": re.compile(
        r"(exclu|ineligible|not\s+eligible|disqualif|shall\s+not|cannot\s+apply|barred|prohibit|except|"
        r"tax\s*payer|income\s*tax|government\s*(?:employee|servant)|rejected|"
        r"अपात्र|वर्जित|बाहर|अयोग्य|தகுதியற்ற|નહીં|বাদ)", re.I),
    "documents": re.compile(
        r"(document|certificate|card|aadhaar|pan\b|ration|domicile|caste|income\s*cert|marksheet|"
        r"passbook|udid|e-?shram|udyam|proof|record|registration|"
        r"दस्तावेज|दस्तावेज़|प्रमाण|कागदपत्रे|নথি|সনদ|દસ્તાવેજ|પ્રમાણપત્ર|ஆவணம்|சான்றிதழ்)", re.I),
    "income": re.compile(
        r"(income|salary|earning|lakh|lac|crore|bpl|rs\.?\s*[\d,]+|₹\s*[\d,]+|ceiling|per\s*annum|"
        r"आय|आमदनी|उत्पन्न|আয়|આવક|வருமானம்)", re.I),
    "age": re.compile(
        r"(\bage\b|aged|\byears\b|\byrs\b|dob|birth|older|younger|senior|minor|adult|"
        r"आयु|उम्र|वर्ष|वय|বয়স|ઉંમર|வயது)", re.I),
    "state": re.compile(
        r"(resident|domicile|state\b|all\s*india|central|union\s*territory|district|"
        r"madhya\s*pradesh|rajasthan|haryana|karnataka|maharashtra|uttar\s*pradesh|kerala|tamil\s*nadu|gujarat|west\s*bengal|"
        r"राज्य|निवासी|राज्याचे|রাজ্য|રાજ્ય|மாநிலம்)", re.I),
    "process": re.compile(
        r"(apply|portal|website|online|offline|steps|procedure|process|register|submit|verify|csc|gram\s*panchayat|"
        r"https?://|आवेदन|प्रक्रिया|अर्ज|আবেদন|અરજી|விண்ணப்பம்|விண்ணப்பிக்க|ஆன்லைன்)", re.I),
    "benefit": re.compile(
        r"(benefit|amount|rs\.?|₹|inr|assistance|aid|grant|stipend|pension|subsidy|loan|fellowship|"
        r"insurance|coverage|reimburse|waiver|support|scholarship|per\s*(?:year|month|annum)|"
        r"लाभ|राशि|सहायता|अनुदान|पेंशन|मदत|সুবিধা|সাহায্য|લાભ|સહાય|உதவி|நலன்)", re.I),
}

_STRICT_EVIDENCE_INTENTS = frozenset({"deadline", "exclusions", "documents", "income", "age", "state", "process", "benefit"})
_EVIDENCE_CACHE: OrderedDict[tuple, dict] = OrderedDict()
_CACHE_LOCK = Lock()
_CACHE_MAX_ITEMS = 512


def classify_question_intent(question: str) -> str:
    q = (question or "").strip()
    if not q:
        return "general"
    for intent, pat in _INTENT_RULES:
        if pat.search(q):
            return intent
    return "general"


def _passage_supports_intent(intent: str, citation: dict) -> bool:
    if intent not in _STRICT_EVIDENCE_INTENTS:
        return True
    haystack = " ".join(
        str(citation.get(k) or "") for k in ("section", "title", "quote")
    )
    if intent == "documents" and citation.get("documents"):
        return True
    pat = _INTENT_EVIDENCE_PATTERNS.get(intent)
    if not pat:
        return True
    return bool(pat.search(haystack))

_TERM_TO_CONCEPT: dict[str, set[str]] = {}
for _concept, _words in _CIVIC_CONCEPTS.items():
    for _w in _words:
        _TERM_TO_CONCEPT.setdefault(_w, set()).add(_concept)


def _stem(token: str) -> str:
    if len(token) > 4 and token.endswith("ies"):
        return token[:-3] + "y"
    if len(token) > 5 and token.endswith("ing"):
        return token[:-3]
    if len(token) > 4 and token.endswith("ed"):
        return token[:-2]
    if len(token) > 4 and token.endswith("es"):
        return token[:-2]
    if len(token) > 3 and token.endswith("s") and not token.endswith("ss"):
        return token[:-1]
    return token


def _tokens_and_concepts(text: str) -> tuple[set[str], set[str], set[str]]:
    # Preserve Indic combining vowel signs/matras instead of splitting on `\w+`.
    chunks = re.findall(r"[^\s\.,;:!?\"'()\[\]{}/\\|<>₹]+", (text or "").casefold())
    raw = [t for t in chunks if t and t not in _STOP_WORDS]
    stems = {_stem(t) for t in raw}
    concepts = set()
    for t in raw:
        concepts.update(_TERM_TO_CONCEPT.get(t, ()))
        concepts.update(_TERM_TO_CONCEPT.get(_stem(t), ()))
    return set(raw), stems, concepts


def _char_ngrams(text: str, n: int = 3) -> set[str]:
    clean = re.sub(r"\s+", " ", (text or "").casefold()).strip()
    if len(clean) < n:
        return {clean} if clean else set()
    return {clean[i:i + n] for i in range(len(clean) - n + 1)}


def _tfidf_similarity(question: str, quotes: list[str]) -> list[float]:
    if not quotes:
        return []
    try:
        from sklearn.feature_extraction.text import TfidfVectorizer
        from sklearn.metrics.pairwise import cosine_similarity
        vec = TfidfVectorizer(analyzer="char_wb", ngram_range=(3, 5), sublinear_tf=True)
        matrix = vec.fit_transform([question] + quotes)
        sims = cosine_similarity(matrix[0:1], matrix[1:]).flatten()
        return [float(s) for s in sims]
    except Exception:
        q_ng = _char_ngrams(question)
        out = []
        for qt in quotes:
            c_ng = _char_ngrams(qt)
            out.append((len(q_ng & c_ng) / len(q_ng | c_ng)) if (q_ng and c_ng) else 0.0)
        return out


_GENERIC_AVAILABILITY_WORDS = frozenset({
    "provide", "provides", "give", "gives", "offer", "offers", "under", "scheme", "yojana",
    "eligible", "eligibility", "receive", "available", "benefit", "benefits", "subsidy",
    "subsidized", "subsidised", "free", "much", "many", "tell", "about", "what", "which",
    "does", "will", "would", "could", "should", "have", "there", "their", "them", "this",
    "that", "with", "from", "into", "through", "apply", "online", "application", "farming",
    "farmer", "farmers", "student", "students", "women", "citizen", "citizens", "help",
    "money", "financial", "assistance", "support", "government", "india", "indian",
})


def _flan_encoder_similarity(question: str, quotes: list[str], seq_dir: str) -> list[float] | None:
    """Compute local FLAN-T5 encoder cosine similarity without external APIs or extra weights."""
    if not seq_dir or not quotes:
        return None
    try:
        tokenizer, model = load_model(seq_dir)
        encoder = getattr(model, "get_encoder", lambda: None)()
        if encoder is None:
            return None
        import torch
        texts = [question] + quotes
        encoded = tokenizer(texts, return_tensors="pt", padding=True, truncation=True, max_length=256)
        with torch.no_grad():
            out = encoder(**encoded)
            hidden = out.last_hidden_state
            mask = encoded["attention_mask"].unsqueeze(-1).float()
            pooled = (hidden * mask).sum(dim=1) / mask.sum(dim=1).clamp(min=1e-9)
            normed = torch.nn.functional.normalize(pooled, p=2, dim=1)
            q_vec = normed[0:1]
            sims = torch.matmul(normed[1:], q_vec.transpose(0, 1)).squeeze(1)
        return [max(0.0, float(v)) for v in sims.tolist()]
    except Exception:
        return None


def _score_citation(question: str, citation: dict, intent: str | None = None, tfidf_sim: float | None = None, scheme_concepts: set[str] | None = None, all_scheme_stems: set[str] | None = None) -> float:
    q_raw, q_stems, q_concepts = _tokens_and_concepts(question)
    if not q_raw and not q_concepts:
        return 0.0
    intent = intent or classify_question_intent(question)
    quote = str(citation.get("quote") or "")
    header = f"{citation.get('title', '')} {citation.get('section', '')}"
    _, title_stems, _ = _tokens_and_concepts(str(citation.get("title") or ""))
    c_raw, c_stems, c_concepts = _tokens_and_concepts(quote)
    h_raw, h_stems, h_concepts = _tokens_and_concepts(header)

    topical_c_stems = q_stems & (c_stems - title_stems)
    direct_stem_hits = len(topical_c_stems)
    header_stem_hits = len(q_stems & (h_stems - title_stems))
    matched_concepts = q_concepts & (c_concepts | h_concepts)
    concept_hits = len(matched_concepts)
    if direct_stem_hits == 0 and concept_hits == 0:
        return 0.0

    # Domain/stakeholder concept consistency: reject cross-group mismatches
    # (e.g. farmer query against student scheme or student passage), while allowing
    # sub-sections like "Exclusions" inside an authenticated scheme mentioning that group.
    _STAKEHOLDER_CONCEPTS = {"farmer", "student", "women", "disability"}
    asked_stakeholders = q_concepts & _STAKEHOLDER_CONCEPTS
    passage_stakeholders = (c_concepts | h_concepts) & _STAKEHOLDER_CONCEPTS
    pool_stakeholders = (scheme_concepts or passage_stakeholders) & _STAKEHOLDER_CONCEPTS
    if asked_stakeholders:
        if pool_stakeholders and not (asked_stakeholders & pool_stakeholders):
            return 0.0
        if passage_stakeholders and not (asked_stakeholders & passage_stakeholders):
            return 0.0

    # Specific-entity availability guard for boolean questions ("Does X provide electric tractors?"):
    # if the question names specific ASCII entity terms outside generic/scheme-title vocabulary
    # that do not appear anywhere in the scheme's evidence, do not match a generic passage.
    if intent in ("general", "benefit") and re.match(r"^\s*(?:does|do|is|are|can|will)\b", (question or "").casefold()):
        pool_stems = all_scheme_stems if all_scheme_stems is not None else (c_stems | h_stems)
        unmatched_specific = [
            t for t in q_raw
            if t.isascii() and len(t) >= 4
            and t not in _GENERIC_AVAILABILITY_WORDS
            and t not in title_stems
            and _stem(t) not in title_stems
            and t not in pool_stems
            and _stem(t) not in pool_stems
            and not (_TERM_TO_CONCEPT.get(t, set()) & (c_concepts | h_concepts))
        ]
        if unmatched_specific:
            return 0.0

    # Require substantive grounding: generic queries with only 1 broad concept and zero lexical overlap abstain.
    if direct_stem_hits == 0 and concept_hits < 2 and intent == "general":
        return 0.0

    # Strict intent-evidence gate: never return a benefit passage for a deadline query
    # merely because a stakeholder keyword ('farmer') matched.
    if not _passage_supports_intent(intent, citation):
        return 0.0

    # Reward matched concepts, concept density, section alignment, and n-gram similarity.
    concept_density = sum(
        1 for w in (c_raw | h_raw) if any(mc in _TERM_TO_CONCEPT.get(w, ()) for mc in matched_concepts)
    )
    intent_header_bonus = 3.0 if (intent in _INTENT_EVIDENCE_PATTERNS and _INTENT_EVIDENCE_PATTERNS[intent].search(str(citation.get("section") or ""))) else 0.0
    sim = tfidf_sim if tfidf_sim is not None else 0.0
    if tfidf_sim is None:
        q_ng = _char_ngrams(question)
        c_ng = _char_ngrams(quote)
        sim = (len(q_ng & c_ng) / len(q_ng | c_ng)) if (q_ng and c_ng) else 0.0

    score = (
        (direct_stem_hits * 2.0)
        + (concept_hits * 1.5)
        + (min(6, concept_density) * 0.6)
        + (header_stem_hits * 0.5)
        + intent_header_bonus
        + (sim * 2.0)
    )
    return score


def preload_local_models() -> dict[str, bool]:
    """Safely preload configured offline local model directories if present."""
    loaded = {"seq2seq": False, "embeddings": False}
    seq_dir = os.getenv("LOCAL_MODEL_DIR", "").strip()
    if seq_dir and os.path.isdir(seq_dir):
        try:
            load_model(seq_dir)
            loaded["seq2seq"] = True
        except Exception:
            pass
    emb_dir = os.getenv("LOCAL_EMBEDDING_DIR", "").strip()
    if emb_dir and os.path.isdir(emb_dir):
        try:
            load_embedding_model(emb_dir)
            loaded["embeddings"] = True
        except Exception:
            pass
    return loaded


def clear_evidence_cache() -> None:
    with _CACHE_LOCK:
        _EVIDENCE_CACHE.clear()


def _citation_digest(citations: list[dict]) -> str:
    payload = json.dumps(
        [(c.get("scheme_key"), c.get("rule_version"), c.get("section"), c.get("quote"), c.get("url")) for c in citations],
        sort_keys=True,
        ensure_ascii=False,
        default=str,
    )
    return hashlib.sha256(payload.encode("utf-8")).hexdigest()[:16]


def answer(question, citations, scheme_key=None, rule_version=None):
    """Retrieve and extract strictly grounded spans from reviewed text. Never sends citizen profile externally."""
    intent = classify_question_intent(question)
    filtered = [
        c for c in (citations or [])
        if not scheme_key or not c.get("scheme_key") or c.get("scheme_key") == scheme_key
    ]
    if not filtered:
        return {
            "answer": None,
            "citation": None,
            "mode": "unavailable",
            "intent": intent,
            "reason": "No reviewed official passages are available for this scheme.",
        }

    seq_dir = os.getenv("LOCAL_MODEL_DIR", "").strip()
    emb_dir = os.getenv("LOCAL_EMBEDDING_DIR", "").strip()
    cache_key = (
        scheme_key or "",
        rule_version,
        _citation_digest(filtered),
        (question or "").strip().casefold(),
        seq_dir,
        emb_dir,
        id(load_model),
        id(load_embedding_model),
    )
    with _CACHE_LOCK:
        cached = _EVIDENCE_CACHE.get(cache_key)
        if cached is not None:
            _EVIDENCE_CACHE.move_to_end(cache_key)
            return dict(cached)

    quotes = [str(c.get("quote") or "") for c in filtered]
    tfidf_sims = _tfidf_similarity(question, quotes)
    scheme_concepts: set[str] = set()
    all_scheme_stems: set[str] = set()
    for c in filtered:
        _, cs, cc = _tokens_and_concepts(f"{c.get('title', '')} {c.get('section', '')} {c.get('quote', '')}")
        scheme_concepts.update(cc)
        all_scheme_stems.update(cs)
    scored = [
        (
            round(
                _score_citation(
                    question,
                    c,
                    intent=intent,
                    tfidf_sim=tfidf_sims[idx],
                    scheme_concepts=scheme_concepts,
                    all_scheme_stems=all_scheme_stems,
                ),
                4,
            ),
            idx,
            c,
        )
        for idx, c in enumerate(filtered)
    ]
    candidates = [item for item in scored if item[0] >= 1.5]

    emb_used = False
    if emb_dir and len(candidates) > 0:
        try:
            emb_model = load_embedding_model(emb_dir)
            q_vec = emb_model.encode(question, normalize_embeddings=True)
            c_vecs = emb_model.encode([c[2]["quote"] for c in candidates], normalize_embeddings=True)
            reranked = []
            for (lex_score, idx, c), vec in zip(candidates, c_vecs):
                cos = float(sum(float(a) * float(b) for a, b in zip(q_vec, vec)))
                reranked.append((round(lex_score + max(0.0, cos) * 3.0, 4), idx, c))
            candidates = reranked
            emb_used = True
        except Exception:
            pass
    elif seq_dir and len(candidates) > 1 and os.getenv("USE_LOCAL_ENCODER_EMBEDDINGS", "true").strip().lower() in ("1", "true", "yes"):
        enc_sims = _flan_encoder_similarity(question, [c[2]["quote"] for c in candidates], seq_dir)
        if enc_sims:
            candidates = [
                (round(lex_score + max(0.0, sim) * 2.5, 4), idx, c)
                for (lex_score, idx, c), sim in zip(candidates, enc_sims)
            ]
            emb_used = True

    if not candidates:
        res = {
            "answer": None,
            "citation": None,
            "mode": "unavailable",
            "intent": intent,
            "reason": f"Official reviewed passages do not state {intent.replace('_', ' ')} details for this question.",
        }
        with _CACHE_LOCK:
            _EVIDENCE_CACHE[cache_key] = dict(res)
            if len(_EVIDENCE_CACHE) > _CACHE_MAX_ITEMS:
                _EVIDENCE_CACHE.popitem(last=False)
        return res

    best_score, _, best = max(candidates, key=lambda x: x[0])
    quote = best["quote"]
    _, _, q_concepts = _tokens_and_concepts(question)
    _, _, c_concepts = _tokens_and_concepts(f"{quote} {best.get('section', '')}")
    matched_concepts = sorted(q_concepts & c_concepts)

    output = {
        "answer": quote,
        "citation": best,
        "mode": "semantic" if emb_used else "excerpt",
        "intent": intent,
        "score": best_score,
        "semantic_reranked": emb_used,
        **({"matched_concepts": matched_concepts} if matched_concepts else {}),
    }

    if seq_dir and _inference.acquire(blocking=False):
        try:
            tokenizer, model = load_model(seq_dir)
            tokens = tokenizer(f"question: {question} context: {quote}", return_tensors="pt",
                               truncation=True, max_length=512)
            ids = model.generate(**tokens, max_new_tokens=60, do_sample=False)
            span = tokenizer.decode(ids[0], skip_special_tokens=True).strip()
            # Keep full reviewed quotation visible; attach grounded highlight when span matches verbatim.
            if span:
                pos = quote.casefold().find(span.casefold())
                if pos != -1:
                    exact_span = quote[pos:pos + len(span)]
                    output.update(mode="local", highlight=exact_span)
                else:
                    # Also produce a grounded concise note only if every number in span exists in quote.
                    quote_nums = set(re.findall(r"\d+(?:[.,]\d+)?", quote))
                    span_nums = set(re.findall(r"\d+(?:[.,]\d+)?", span))
                    if span_nums.issubset(quote_nums) and len(span) >= 4:
                        output.update(mode="local", summary=span)
        except Exception:
            pass  # Missing runtime or weights: retain the exact reviewed quotation.
        finally:
            _inference.release()

    with _CACHE_LOCK:
        _EVIDENCE_CACHE[cache_key] = dict(output)
        if len(_EVIDENCE_CACHE) > _CACHE_MAX_ITEMS:
            _EVIDENCE_CACHE.popitem(last=False)
    return output

def recheck(collection, doc):
    """Refresh the exact reviewed snapshots. Never silently approve changed text."""
    changes = {"evidence_checked_at": datetime.now(timezone.utc)}
    try:
        pages = {}
        for citation in doc["citations"]:
            url = citation["url"]
            if url not in pages:
                pages[url] = text_of(url)
            page = pages[url][citation.get("page")]
            if hashlib.sha256(page.encode()).hexdigest() != citation["page_hash"]:
                changes["evidence_conflict"] = True
                break
        changes["evidence_unavailable"] = False
    except Exception:
        changes["evidence_unavailable"] = True
    collection.update_one({"_id": doc["_id"], "revision": doc["revision"], "published": True},
                          {"$set": changes})
    return changes


if __name__ == "__main__":
    from database import db
    catalogue = db[os.getenv("SCHEMES_COLLECTION", "schemes")]
    for record in catalogue.find({"published": True, "revision": {"$exists": True},
                                  "citations.0": {"$exists": True}}, {"history": 0}):
        recheck(catalogue, record)
