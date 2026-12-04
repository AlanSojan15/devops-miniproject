import os

import app as app_module

app_module.app.testing = True
client = app_module.app.test_client()


def test_home():
    resp = client.get("/")
    assert resp.status_code == 200
    data = resp.get_json()
    assert data["service"] == "devops-miniproject-app"


def test_health():
    resp = client.get("/health")
    assert resp.status_code == 200
    assert resp.get_json()["status"] == "ok"


def test_ready():
    resp = client.get("/ready")
    assert resp.status_code == 200


def test_metrics_endpoint_exposes_prometheus_format():
    resp = client.get("/metrics")
    assert resp.status_code == 200
    body = resp.get_data(as_text=True)
    assert "app_requests_total" in body


def test_orders_always_succeed_when_failure_rate_zero():
    os.environ["ORDER_FAILURE_RATE"] = "0"
    resp = client.post("/orders")
    assert resp.status_code == 201
    assert resp.get_json()["status"] == "success"


def test_orders_always_fail_when_failure_rate_one():
    os.environ["ORDER_FAILURE_RATE"] = "1"
    resp = client.post("/orders")
    assert resp.status_code == 500
    assert resp.get_json()["status"] == "failed"
    os.environ["ORDER_FAILURE_RATE"] = "0.1"


def test_generate_load():
    resp = client.get("/load/10")
    assert resp.status_code == 200
    data = resp.get_json()
    assert data["generated"] == 10
    assert data["results"]["success"] + data["results"]["failed"] == 10
