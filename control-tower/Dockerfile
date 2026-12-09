FROM python:3.11-alpine

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PORT=8080 \
    CONTROL_TOWER_MODE=live \
    SCO_URL=http://webgateway \
    SCO_NAMESPACE=SC \
    DATASET_DIR=/app/dataset \
    HUMIDITY_FILE=/app/data/humidity_readings.csv

WORKDIR /app/control-tower

COPY control-tower/server.py control-tower/offline.py ./
COPY control-tower/static ./static
COPY dataset /app/dataset
COPY data/humidity_readings.csv /app/data/humidity_readings.csv

RUN adduser -D -H appuser
USER appuser

EXPOSE 8080
CMD ["python", "server.py"]
