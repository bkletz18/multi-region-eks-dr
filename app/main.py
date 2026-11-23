"""Work-order API: technicians log maintenance jobs for plant equipment."""
import json
import os
import time
import uuid

from fastapi import FastAPI, Header, HTTPException
from pydantic import BaseModel

DATA_FILE = os.getenv("DATA_FILE")  # unset = in-memory only (old behavior)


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
START = time.time()
ORDERS = load_orders()  # file on a PVC for now; DynamoDB arrives with multi-region DR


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
    ORDERS[order_id] = order.model_dump()
    save_orders()
    return {"id": order_id, **ORDERS[order_id]}


@app.get("/orders")
def list_orders():
    return ORDERS


@app.get("/burn")  # burns CPU for half a second, to test autoscaling
def burn():
    end = time.time() + 0.5
    while time.time() < end:
        pass
    return {"burned": True}