"""Work-order API: technicians log maintenance jobs for plant equipment."""
import json
import os
import time
import uuid

import boto3
from prometheus_client import Counter
from prometheus_fastapi_instrumentator import Instrumentator
from fastapi import FastAPI, Header, HTTPException
from pydantic import BaseModel
from prometheus_client import Counter
from prometheus_fastapi_instrumentator import Instrumentator

# Cloud: TABLE_NAME set -> DynamoDB global table (AWS_REGION picks the local copy)
TABLE_NAME = os.getenv("TABLE_NAME")
table = boto3.resource("dynamodb").Table(TABLE_NAME) if TABLE_NAME else None

# Local (kind): no TABLE_NAME -> memory, persisted to a JSON file on a PVC so the
# app runs without AWS. Single-writer only: each replica would overwrite the file.
DATA_FILE = os.getenv("DATA_FILE")  # unset = in-memory only


def load_orders():
    if DATA_FILE and os.path.exists(DATA_FILE):
        with open(DATA_FILE) as f:
            return json.load(f)
    return {}


def save_orders():
    if DATA_FILE:
        with open(DATA_FILE, "w") as f:
            json.dump(ORDERS, f)


app = FastAPI()

# Exposes /metrics: request counts and latency per endpoint, plus process stats
Instrumentator().instrument(app).expose(app)

# A business metric: work orders created, by region
ORDERS_CREATED = Counter("workorders_created_total", "Work orders created", ["region"])
START = time.time()
ORDERS = load_orders()  # local mode only; unused when TABLE_NAME is set


class WorkOrder(BaseModel):
    asset: str
    issue: str
    priority: str = "normal"


@app.get("/")
def info():
    return {
        "service": "work-orders",
        "region": os.getenv("REGION", "local"),
        "version": os.getenv("APP_VERSION", "dev"),
    }


@app.get("/healthz")  # liveness: the process is alive
def healthz():
    return {"status": "ok"}


@app.get("/readyz")  # readiness: warmed up and able to serve
def readyz():
    if time.time() - START < int(os.getenv("WARMUP_SECONDS", "5")):
        raise HTTPException(503, "warming up")
    return {"status": "ready"}


@app.post("/orders", status_code=201)
def create_order(order: WorkOrder, x_api_key: str = Header(default="")):
    if x_api_key != os.getenv("API_KEY"):
        raise HTTPException(401, "invalid API key")
    order_id = str(uuid.uuid4())[:8]
    item = {"id": order_id, **order.model_dump(), "created_in": os.getenv("REGION", "local")}
    if table:
        table.put_item(Item=item)    # cloud: the global table
    else:
        ORDERS[order_id] = item      # local: memory, plus the JSON file
        save_orders()
    ORDERS_CREATED.labels(region=os.getenv("REGION", "local")).inc()
    return item


@app.get("/orders")
def list_orders():
    if table:
        return table.scan()["Items"]
    return list(ORDERS.values())


@app.get("/burn")  # burns CPU for half a second, to test autoscaling
def burn():
    end = time.time() + 0.5
    while time.time() < end:
        pass
    return {"burned": True}