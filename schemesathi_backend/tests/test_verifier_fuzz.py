"""Seeded differential test: faithful rules must verify, every single-fault mutation must be rejected."""
import random

import evidence
from eligibility.eligibility_engine import ConditionGroup, Criterion, StructuredSchemeRules

# (phrase, bound-kwargs) per field; {v} is the number
AGE = [("at least {v} years of age", dict(min_value=1)), ("{v} years of age or above", dict(min_value=1)),
       ("above {v} years of age", dict(min_value=1, min_exclusive=True)), ("older than {v} years", dict(min_value=1, min_exclusive=True)),
       ("below {v} years of age", dict(max_value=1, max_exclusive=True)), ("under {v} years of age", dict(max_value=1, max_exclusive=True)),
       ("up to {v} years of age", dict(max_value=1)), ("not more than {v} years of age", dict(max_value=1)),
       ("not exceeding {v} years of age", dict(max_value=1))]
INC = [("annual income not exceeding Rs {v}", dict(max_value=1)), ("annual income must not exceed ₹{v}", dict(max_value=1)),
       ("annual income up to Rs {v}", dict(max_value=1)), ("annual income below Rs {v}", dict(max_value=1, max_exclusive=True)),
       ("annual income of at least Rs {v}", dict(min_value=1))]
PWD = [("at least {v}% disability", dict(min_value=1)), ("{v}% disability or more", dict(min_value=1))]
FIELDS = {"age": ("age", "dob", AGE, (18, 21, 25, 35, 40, 60)),
          "income": ("income", "annual_income", INC, (100000, 250000, 300000, 600000)),
          "disability": ("disability", "disability_percentage", PWD, (40, 50, 75, 80, 100))}


def build(rng, n):
    chosen = rng.sample(sorted(FIELDS), n)
    parts, criteria = [], []
    for name in chosen:
        ctype, fname, templates, values = FIELDS[name]
        phrase, bound = rng.choice(templates)
        v = rng.choice(values)
        text = f"{v:,}" if name == "income" and rng.random() < .5 else str(v)
        parts.append(phrase.format(v=text))
        criteria.append(Criterion(rule_id=name, condition_type=ctype, field_name=fname, description=name,
                                  **{k: (v if k.endswith("value") else x) for k, x in bound.items()}))
    lead = rng.choice(["Applicants must have ", "Eligible persons have ", "The beneficiary must have "])
    sentence = lead + " and ".join(parts) + "."
    return sentence.replace("have at least", "have at least").replace("have annual", "have annual"), criteria


def verdict(source, criteria):
    rules = StructuredSchemeRules(scheme_key="fz", root_group=ConditionGroup(conditions=criteria))
    p = [evidence.Passage(url="https://x.gov.in/a", title="T", authority="A", reference="v", section="s", quote=source,
                          valid_until="2099-01-01", rule_ids=[c.rule_id for c in criteria])]
    return evidence.verify_scheme_rules_semantically(rules, p, source_text=source)[0]


def mutants(criteria, rng):
    for i, c in enumerate(criteria):
        d = c.model_dump()
        if c.min_value is not None:
            yield "wrong_value", i, {**d, "min_value": c.min_value + (7 if c.condition_type.value != "income" else 50000)}
            yield "flip_exclusive", i, {**d, "min_exclusive": not c.min_exclusive}
            yield "flip_direction", i, {**d, "min_value": None, "max_value": c.min_value, "min_exclusive": False}
        if c.max_value is not None:
            yield "wrong_value", i, {**d, "max_value": c.max_value + (7 if c.condition_type.value != "income" else 50000)}
            yield "flip_exclusive", i, {**d, "max_exclusive": not c.max_exclusive}
            yield "flip_direction", i, {**d, "max_value": None, "min_value": c.max_value, "max_exclusive": False}
    if len(criteria) > 1:
        yield "dropped_condition", rng.randrange(len(criteria)), None


def test_faithful_rules_verify_and_every_single_fault_is_rejected():
    rng = random.Random(20260101)
    faithful = rejected_faithful = mutated = accepted_mutants = 0
    bad = []
    for _ in range(300):
        source, criteria = build(rng, rng.choice((1, 2, 3)))
        faithful += 1
        if not verdict(source, criteria):
            rejected_faithful += 1
            bad.append(("FALSE REJECT", source))
        for kind, i, data in mutants(criteria, rng):
            mutated += 1
            muts = [c for j, c in enumerate(criteria) if j != i] if data is None else \
                [Criterion.model_validate(data) if j == i else c for j, c in enumerate(criteria)]
            if verdict(source, muts):
                accepted_mutants += 1
                bad.append((f"FALSE ACCEPT {kind}", source, [c.model_dump(include={'rule_id', 'min_value', 'max_value', 'min_exclusive', 'max_exclusive'}) for c in muts]))
    print(f"\nfuzz: faithful={faithful} false_rejects={rejected_faithful} mutants={mutated} false_accepts={accepted_mutants}")
    assert accepted_mutants == 0, bad[:5]
    assert rejected_faithful == 0, bad[:5]


def test_range_wordings_roundtrip_and_reject_single_faults():
    rng = random.Random(7)
    forms = ["aged between {a} and {b} years", "aged {a} to {b} years", "aged {a}-{b} years", "of age between {a} and {b} years"]
    inc_forms = ["annual income between Rs {a} and Rs {b}", "annual income from Rs {a} to Rs {b}"]
    accepted = rejected = total = 0
    for _ in range(200):
        a = rng.choice((18, 21, 25, 30)); b = a + rng.choice((10, 15, 20, 30))
        src = "Applicants must be " + rng.choice(forms).format(a=a, b=b) + "."
        mk = lambda lo, hi, **kw: [Criterion(rule_id="age", condition_type="age", field_name="dob", description="age",
                                             min_value=lo, max_value=hi, **kw)]
        total += 1
        rejected += not verdict(src, mk(a, b))
        for bad in (mk(a, b + 5), mk(a + 3, b), mk(a, b, max_exclusive=True), mk(a, None), mk(None, b), mk(b, a)):
            accepted += verdict(src, bad)
    for _ in range(100):
        a, b = rng.choice((100000, 150000)), rng.choice((250000, 300000))
        src = "Applicants must have " + rng.choice(inc_forms).format(a=f"{a:,}", b=f"{b:,}") + "."
        mk = lambda lo, hi: [Criterion(rule_id="inc", condition_type="income", field_name="annual_income", description="i", min_value=lo, max_value=hi)]
        total += 1
        rejected += not verdict(src, mk(a, b))
        for bad in (mk(a, b + 50000), mk(None, b), mk(a, None)):
            accepted += verdict(src, bad)
    print(f"\nrange fuzz: faithful={total} false_rejects={rejected} false_accepts={accepted}")
    assert accepted == 0 and rejected == 0
