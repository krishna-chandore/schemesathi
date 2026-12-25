"""State normalisation must be case-insensitive, unique-match only, and never pick an arbitrary state."""
import os

for name in ("BASE_URL", "API_URL", "DETAIL_API_URL", "DOCUMENTS_API_URL", "DATASET_JSON", "DATASET_CSV"):
    os.environ.setdefault(name, "https://example.invalid/" + name.lower())

import pytest

from scraper import CENTRAL, resolve_state_name
from source_requirements import STATES

AVAILABLE = [CENTRAL, *STATES]


@pytest.mark.parametrize("state", STATES)
def test_every_state_and_union_territory_resolves_in_any_case(state):
    for variant in (state, state.upper(), state.lower(), "  " + state.title() + " "):
        assert resolve_state_name(variant, AVAILABLE) == state


def test_goa_is_identical_in_every_case():
    assert {resolve_state_name(v, AVAILABLE) for v in ("Goa", "goa", "GOA", " gOa ")} == {"Goa"}


@pytest.mark.parametrize("abbr,expected", [("MP", "Madhya Pradesh"), ("mp", "Madhya Pradesh"), ("M.P.", "Madhya Pradesh"),
                                           ("UP", "Uttar Pradesh"), ("RJ", "Rajasthan"), ("tn", "Tamil Nadu"),
                                           ("Orissa", "Odisha"), ("J&K", None)])
def test_abbreviations(abbr, expected):
    assert resolve_state_name(abbr, AVAILABLE) == expected


@pytest.mark.parametrize("fragment", ["Pradesh", "pradesh", "Uttar", "Nadu x", "a", "q", "xyz", "or", "", "   ", "Indiaa"])
def test_ambiguous_or_unknown_fragments_stay_unresolved(fragment):
    assert resolve_state_name(fragment, AVAILABLE) is None


def test_pradesh_never_selects_andhra_pradesh():
    assert resolve_state_name("Pradesh", AVAILABLE) != "Andhra Pradesh"


@pytest.mark.parametrize("fragment,expected", [("Andhra", "Andhra Pradesh"), ("Madhya", "Madhya Pradesh"), ("Kashmir", "Jammu and Kashmir"),
                                               ("Andaman", "Andaman and Nicobar Islands")])
def test_unique_fragments_resolve(fragment, expected):
    got = resolve_state_name(fragment, AVAILABLE)
    assert got == expected


def test_central_aliases():
    for v in ("Central", "all india", "NATIONAL"):
        assert resolve_state_name(v, AVAILABLE) == CENTRAL


def test_ampersand_and_and_are_equivalent():
    assert resolve_state_name("Andaman and Nicobar Islands", ["Andaman & Nicobar Islands"]) == "Andaman & Nicobar Islands"
