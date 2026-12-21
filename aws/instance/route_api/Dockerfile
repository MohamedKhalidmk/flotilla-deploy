# The route API and the learner (same image): Flotilla's own route code (flotilla.core.system.answer, as in run-03) behind a small FastAPI app.
# Flotilla is mounted at /opt/flotilla (a clone of the public repo at FLOTILLA_REF), so its code is not baked in.
FROM python:3.12-slim
RUN apt-get update && apt-get install -y --no-install-recommends make curl && apt-get clean
RUN pip install --no-cache-dir torch --index-url https://download.pytorch.org/whl/cpu
COPY requirements.txt /tmp/requirements.txt
RUN pip install --no-cache-dir -r /tmp/requirements.txt \
    && python -c "import nltk; nltk.download('punkt', quiet=True); nltk.download('punkt_tab', quiet=True)"
RUN useradd -m -u 1000 flotilla
USER flotilla
ENV PYTHONPATH=/opt/flotilla:/opt/route_api PYTHONUNBUFFERED=1
WORKDIR /opt/route_api
CMD ["uvicorn", "app:app", "--host", "127.0.0.1", "--port", "8000"]
