# The stand-in API for tests. It answers like the real flotilla-api image and starts with the same command.
FROM python:3.12-slim
WORKDIR /app
ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
RUN pip install --no-cache-dir fastapi==0.166.0 uvicorn==0.56.0 httpx==0.29.0 pydantic==2.14.4 prometheus-client==0.26.0
COPY service/ service/
USER 10001
EXPOSE 8000
CMD ["uvicorn", "service.app:app", "--host", "0.0.0.0", "--port", "8000", "--timeout-graceful-shutdown", "1800"]
