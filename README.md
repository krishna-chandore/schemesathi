# SchemeSathi — Civic AI Platform

SchemeSathi helps citizens explore Indian welfare schemes and document services. It compares optional answers with published rules, explains missing information, answers questions with a grounded Gemini RAG assistant, and links to official sources. Authorities decide applications. The app does not issue or verify documents or submit government applications.

- **Download Android APK:** [Latest GitHub Release](https://github.com/krishna-chandore/schemesathi/releases/latest)
- **Live Backend API:** [https://schemesathi-api-nala.onrender.com](https://schemesathi-api-nala.onrender.com) ([API Docs](https://schemesathi-api-nala.onrender.com/docs) · [Health Check](https://schemesathi-api-nala.onrender.com/health/database))
- **Tech Stack:** Flutter · FastAPI · Docker · MongoDB Atlas · Gemini API (`gemini-3.5-flash-lite`) · Clerk Auth · Render

See the [implementation report](IMPLEMENTATION_REPORT.md) for the audit, validation results, release dependencies and limits.

## 📁 Repository Structure

```
schemesathi/
├── schemesathi_app/             # Flutter Multiplatform Client (Android, Web, iOS)
│   ├── lib/
│   │   ├── auth/                # Clerk authentication & Google login
│   │   ├── citizen_form/        # Citizen setup form, state sync & AppPreferences
│   │   ├── home/                # Home dashboard, upcoming milestones & recommendations
│   │   ├── profile/             # Profile management, language & state selection
│   │   └── schemes/             # Scheme discovery, filter modals & application processes
│   ├── .env.example             # Flutter environment template
│   └── pubspec.yaml
│
├── schemesathi_backend/         # FastAPI Backend & Scraping Microservice (Dockerized)
│   ├── main.py                  # API endpoints (schemes, eligibility, profiles, assistant)
│   ├── rag/                     # Gemini RAG assistant & scheme retrieval layer
│   │   ├── gemini_assistant.py  # Gemini REST client, grounded prompts, caching & fallback
│   │   └── retriever.py         # Scheme retrieval (drop-in slot for HF + Pinecone)
│   ├── eligibility/             # Rule-based eligibility matching
│   │   ├── eligibility_engine.py
│   │   └── eligibility_matcher.py
│   ├── tests/                   # Pytest suites (conftest.py & test_*.py)
│   ├── scraper.py               # MyScheme scraper with parallel prefetch & rich text parser
│   ├── scheme_updater_worker.py # Background cron daemon for scheme updates
│   ├── user_profile_service.py  # User profile CRUD & MongoDB persistence
│   ├── auth_security.py         # Clerk JWT validation & user token verification
│   ├── Dockerfile               # Container config for Render/cloud deployment
│   ├── requirements.txt         # Python dependencies
│   └── .env.example             # Backend environment template
│
└── .gitignore                   # Global ignore preventing secret/artifact leaks
```

---

## Run the API and client independently

Use Python 3.10+ and Flutter with Dart 3.13.5 or compatible. Run the commands in separate PowerShell windows from the repository root. They use the existing Python installation. Keep both local environment files out of Git.

### FastAPI

```powershell
Set-Location schemesathi_backend
python -m pip install -r requirements.txt
if (!(Test-Path .env)) { Copy-Item .env.example .env }
```

Set `MONGO_URI` to the Atlas connection string and set `MONGO_DB` and `DB_NAME` to the same database. Use an authorized database user, an allowed network address and working SRV DNS. Keep credentials on the server. The application has no automatic local database fallback.

Set `CORS_ORIGINS` to your client origin. Guest mode uses a random per-installation bearer credential. Anyone with access to that browser profile can use the guest session. Logging out clears local access. Use HTTPS beyond loopback. For signed sessions configure `CLERK_ISSUER`, optionally `CLERK_AUDIENCE`, and comma-separated `REVIEWER_CLERK_IDS` for authorized reviewers.

```powershell
python -m uvicorn main:app --host 127.0.0.1 --port 8001 --no-access-log
```

Check [database connectivity](http://127.0.0.1:8001/health/database) separately from [API documentation](http://127.0.0.1:8001/docs). A successful ping alone does not establish write permission.

### Flutter web

```powershell
Set-Location schemesathi_app
if (!(Test-Path .env)) { Copy-Item .env.example .env }
flutter pub get
flutter build web --no-pub --no-web-resources-cdn --no-wasm-dry-run
python -m http.server 8080 --bind 127.0.0.1 --directory build/web
```

Open [SchemeSathi](http://127.0.0.1:8080/). **Explore Schemes as Guest** opens the [published catalogue](http://127.0.0.1:8080/#/schemes) directly. **Get Started** opens the profile flow. After submitting, choose **My eligibility** and a scheme. Save optional follow-up answers to refresh recommendations. Answers apply to that scheme and rule version and can be cleared. Use `BACKEND_URL=http://127.0.0.1:8001` for this build. Rebuild after changing client configuration. Flutter assets are public. Only put the API URL and optional Clerk **publishable** key there. Android Google login also needs the correct Clerk instance and registered callback. Use the emulator host alias `10.0.2.2` or a reachable HTTPS host on a device.

### Catalogue and review

An empty database displays an empty catalogue. The API requires a signed reviewer session for all admin routes. Inspect the request schemas in the API docs.

1. Submit a scheme or document service through `POST /admin/schemes/candidates`, or run the full autonomous pipeline (`scrape + extract/expire + reprocess + machine auto-publish + directory verify + evidence recheck + background citizen matching + telemetry`): `python scheme_updater_worker.py --once --pipeline` (`start_worker.bat`, `schemesathi-worker.service`, and `docker-compose.yml` run this continuously on `UPDATE_INTERVAL_HOURS`). Use only an authorized `MYSCHEME_API_KEY` for keyed access. Dataset imports remain pending until verified against direct `.gov.in`/`.nic.in` sources (`auto_publisher.py`) or approved by an authorized reviewer. Redis is optional.
2. Check background worker telemetry via `GET /health/worker` and run manual batch re-extraction or machine auto-publication via `POST /admin/schemes/seed-rules`, `POST /admin/schemes/reprocess`, and `POST /admin/schemes/auto-publish`. Inspect `GET /admin/schemes/pending-review` for items retained with uncertainty or lacking direct official URLs.
3. Submit `POST /admin/schemes/{scheme_key}/review` with the corrected structured rules, application status and action `approve`. Each rule ID and document name needs coverage in the evidence array. Provide a direct HTTPS government HTML or PDF URL, title, authority, version reference, section, exact quote, valid-until date and a one-based page for PDFs. Check that the text supports the rule. Quote matching alone cannot establish meaning.
4. Use action `withdraw` to remove a record. A changed import requires review again. Run `python evidence.py` periodically to flag changed or unavailable source snapshots. Schedule it separately from catalogue updates. Read the pending queue again to resolve flagged items.

### Automated directory verification

From `schemesathi_backend`, use the configured Atlas connection and a private local directory for reports. These commands never need a language model or a commercial API.

```powershell
python verify_catalogue.py
python verify_catalogue.py --cached-only --publish
```

The first command previews the run. The second publishes title matches from the last 24 hours. To refresh sources and publish in one run, use `python verify_catalogue.py --publish`. A scheduler can run that command before the 30-day listing window expires. No background schedule is installed. Set `--directory` on both commands to override `~/.schemesathi/verification`. Give only trusted operators write access to this location. Never use a snapshot directory supplied by a third party.

* The verifier checks pending Atlas records against their independent public government links, the directories in `state_directories.py` and one bounded set of same-host directory links. It respects robots restrictions, paces requests per host, checks TLS and reads HTML and text PDFs. It excludes myScheme from bulk page requests. The older importer's optional page fallback requires `MYSCHEME_PAGE_ACCESS_AUTHORIZED=true` and [express written permission from myScheme](https://search.myscheme.gov.in/terms-of-use). Leave that setting off unless authorized.
* A title match needs a compatible jurisdiction and source, a consistent import hash and a sufficiently specific title. Name comparisons normalize punctuation, case, ampersands, trailing acronyms and state suffixes. Short, ambiguous and duplicate candidates can remain pending. Automated comparison can still miss renamed schemes or match a historical mention. It cannot establish current availability.
* The operator report includes an outcome for every pending scheme and evidence for every match. The `listing` document stores source, quote, position, snapshot digest, check time and expiry. Concurrent edits block writes. Expiry, rejection, withdrawal, a changed import or a failed recheck hides the listing.
* Browsing exposes the title, state, catalogue filters and source for `verification_scope=official_listing`. The Flutter app shows the date, matching quote and PDF page where available. Eligibility rules, benefits, application links, reminders and checklists require the full review process. The separate `published` flag is reserved for that process.

### Reviewing multiple existing candidates

An authorized database operator can also use `publish_catalogue.py` from the backend directory. This local command has the write permissions of the configured MongoDB user. HTTP review routes still require a signed reviewer. Keep review files outside the repository.

1. Run `python publish_catalogue.py --schema` for the JSON array format. Each item identifies a pending candidate with `scheme_key`, `expected_hash` and `expected_revision` (zero for an unversioned record). Provide a corrected `listing` and an explicit review `decision` with structured rules and source passages. Verify the full listing and links against the issuing authority. Matching text cannot by itself establish the meaning of a condition.
2. Run `python publish_catalogue.py <file> --operator <audit-label>` to download the official sources and check the batch without publishing. This uses the same evidence checks as the review API. On Windows, certificate validation uses the operating system trust store.
3. Inspect the file and retrieved sources. To commit the reviewed batch, repeat the command with `--publish <digest>`. The digest binds the operator label, input and source snapshots. A changed snapshot stops publication. Writes are atomic per scheme. If a concurrent update interrupts a batch, review only the remaining pending entries again.
4. The previous imported data and the decision are retained in MongoDB history. Run `python evidence.py` for periodic checks and review any flagged or expiring snapshots through the reviewer workflow.

### Optional offline language model

Python has no bundled language model. Install `python -m pip install -r requirements-local.txt` (`torch`, `transformers`, `sentence-transformers`, `scikit-learn`, `safetensors`) in the backend directory. To reproduce the tested local setup, download the open model once on a connected machine outside the repository:

```powershell
python -c "from pathlib import Path; from huggingface_hub import snapshot_download; snapshot_download('google/flan-t5-small', revision='0fc9ddf78a1e988dac52e2dac162b0ede4fd74ab', local_dir=Path.home() / 'flan-t5-small', allow_patterns=['*.json','spiece.model','model.safetensors'])"
```

Set `LOCAL_MODEL_DIR` (and optionally `LOCAL_EMBEDDING_DIR` for a local `SentenceTransformer` model directory) in the backend environment to the absolute model folder and restart FastAPI. Keep weights outside the repository. The assistant classifies question intent, scores passages locally, checks scheme-specific isolation, and extracts verbatim highlights via `LOCAL_MODEL_DIR`. If official passages do not cover the requested intent (for example, a missing deadline), the assistant explicitly reports that information as unavailable instead of guessing. Inference uses local files only.

Repeat the 67-question multilingual evaluation suite across all 6 languages (`en`, `hi`, `mr`, `bn`, `gu`, `ta`):

```powershell
Set-Location schemesathi_backend
python eval_local_ai.py
```

### Candidate rules batch (pending review)

`schemesathi_backend/candidate_rules_batch.json` prepares unapproved official Central, Madhya Pradesh, and Rajasthan candidates (`approval_status="pending_review"`, `rule_version=1`) with verified primary `.gov.in`/`.nic.in` source URLs, exact quotations, conditions, exceptions, boundary test cases, and required documents. Candidates remain unapproved until inspected by an authorized reviewer via `publish_catalogue.py` or `POST /admin/schemes/{scheme_key}/review`.

## Tests

The backend suite requires a running disposable MongoDB server (for example a temporary local `mongod --dbpath <temp_dir> --bind_ip 127.0.0.1 --port 27017` instance outside the repository). It defaults to loopback port 27017, uses a randomly named database, and drops that database at teardown. Never point `TEST_MONGO_URI` at the production Atlas deployment.

```powershell
Set-Location schemesathi_backend
python -m pip install pytest
python -m pytest -q --tb=short
Set-Location ../schemesathi_app
flutter analyze --no-pub
flutter test --no-pub --reporter expanded
```

## License

This project is licensed under the Apache 2.0 License.
