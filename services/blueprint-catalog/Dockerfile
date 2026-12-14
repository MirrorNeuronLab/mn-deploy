FROM python:3.12-slim-bookworm
WORKDIR /app
COPY app.py /app/app.py
COPY access.json /app/access.json
USER 65532:65532
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
CMD ["python", "/app/app.py"]
