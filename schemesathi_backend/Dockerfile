FROM python:3.10-slim

WORKDIR /app

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# Optional local AI weights runtime (install requirements-local.txt when building with local LLM support)
ARG INSTALL_LOCAL_AI=false
COPY requirements-local.txt .
RUN if [ "$INSTALL_LOCAL_AI" = "true" ]; then pip install --no-cache-dir -r requirements-local.txt; fi

COPY . .

EXPOSE 8001
CMD ["sh", "-c", "uvicorn main:app --host 0.0.0.0 --port ${PORT:-8001}"]
