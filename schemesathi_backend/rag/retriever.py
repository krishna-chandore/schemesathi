"""Scheme retrieval layer for SchemeSathi RAG.

Currently uses MongoDB state filtering + keyword scoring.
Designed as a drop-in seam for Hugging Face embeddings + Pinecone vector search:
keep the returned dict shape (`scheme_key`, `name`, `state`, `description`, `source_url`)
unchanged so `gemini_assistant.chat_with_gemini` needs zero modifications.
"""
from __future__ import annotations

import re
from typing import Any, Optional

_STOP_WORDS = frozenset({
    "the", "and", "for", "with", "what", "how", "can", "are",
    "from", "this", "that", "scheme", "schemes",
})


def retrieve_relevant_schemes(
    message: str,
    schemes_collection: Any,
    base_query: dict[str, Any],
    *,
    state: Optional[str] = None,
    limit: int = 8,
) -> list[dict[str, Any]]:
    """Retrieve the top relevant published schemes for a user message."""
    query = dict(base_query)
    if state:
        query["$or"] = [
            {"state": re.compile("^" + re.escape(str(state).strip()) + "$", re.I)},
            {"state": re.compile(r"^(all\s*india|national|central)$", re.I)},
            {"data.level": re.compile("^central", re.I)},
        ]

    tokens = [
        t for t in re.findall(r"[a-zA-Z0-9]{3,}", (message or "").lower())
        if t not in _STOP_WORDS
    ]

    scored: list[tuple[int, dict[str, Any]]] = []
    for doc in schemes_collection.find(query, {"history": 0}).limit(100):
        data = doc.get("data") if isinstance(doc.get("data"), dict) else {}
        name = str(doc.get("name") or data.get("title") or "")
        desc = str(data.get("description") or "")
        haystack = f"{name} {doc.get('state') or ''} {desc}".lower()
        score = sum(1 for tok in tokens if tok in haystack)
        scored.append((
            score,
            {
                "scheme_key": doc.get("scheme_key"),
                "name": name,
                "state": doc.get("state") or "All India",
                "description": desc[:300],
                "source_url": doc.get("source_url") or "",
            },
        ))

    scored.sort(key=lambda item: item[0], reverse=True)
    return [item[1] for item in scored[:limit]]
