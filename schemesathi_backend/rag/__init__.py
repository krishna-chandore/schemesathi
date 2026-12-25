"""RAG & AI assistant package for SchemeSathi.

Modules:
- gemini_assistant: Gemini REST client, grounded prompts, caching, and fallback.
- retriever: Scheme retrieval layer (keyword search now; drop-in slot for HF + Pinecone).
"""
from .gemini_assistant import answer_with_gemini, chat_with_gemini, is_gemini_enabled
from .retriever import retrieve_relevant_schemes

__all__ = [
    "answer_with_gemini",
    "chat_with_gemini",
    "is_gemini_enabled",
    "retrieve_relevant_schemes",
]
