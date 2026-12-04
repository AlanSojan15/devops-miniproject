"""
DevOps Mini Project - sample microservice.

A small Flask app that exposes a few business endpoints plus a
Prometheus-compatible /metrics endpoint, so the whole CI/CD ->
Kubernetes -> monitoring pipeline has something real to build,
deploy and observe.
"""
import os
import random
import socket
import time

from flask import Flask, jsonify, request
from prometheus_client import (
    CONTENT_TYPE_LATEST,
    Counter,
    Histogram,
    generate_latest,
)

app = Flask(__name__)

APP_VERSION = os.environ.get("APP_VERSION", "v1")
POD_NAME = socket.gethostname()

# ---------------------------------------------------------------------------
# Prometheus metrics
# ---------------------------------------------------------------------------
REQUEST_COUNT = Counter(
    "app_requests_total",
    "Total number of requests received",
    ["method", "endpoint", "http_status"],
)
REQUEST_LATENCY = Histogram(
    "app_request_latency_seconds",
    "Request latency in seconds",
    ["endpoint"],
)
ORDERS_PROCESSED = Counter(
    "app_orders_processed_total",
    "Total number of orders processed",
    ["status"],
)


@app.before_request
def _start_timer():
    request._start_time = time.time()


@app.after_request
def _record_metrics(response):
    latency = time.time() - getattr(request, "_start_time", time.time())
    endpoint = request.path
    REQUEST_LATENCY.labels(endpoint=endpoint).observe(latency)
    REQUEST_COUNT.labels(
        method=request.method,
        endpoint=endpoint,
        http_status=response.status_code,
    ).inc()
    return response


# ---------------------------------------------------------------------------
# Business routes
# ---------------------------------------------------------------------------
@app.route("/")
def home():
    return jsonify(
        {
            "service": "devops-miniproject-app",
            "version": APP_VERSION,
            "pod": POD_NAME,
            "message": "End-to-end CI/CD + Kubernetes + Monitoring demo",
        }
    )


@app.route("/health")
def health():
    return jsonify({"status": "ok", "version": APP_VERSION, "pod": POD_NAME})


@app.route("/ready")
def ready():
    return jsonify({"status": "ready"})


@app.route("/orders", methods=["POST"])
def create_order():
    """Simulate processing an order; occasionally fails, to give the
    monitoring stack something real to alert on."""
    fail_chance = float(os.environ.get("ORDER_FAILURE_RATE", "0.15"))
    time.sleep(random.uniform(0.01, 0.08))

    if random.random() < fail_chance:
        ORDERS_PROCESSED.labels(status="failed").inc()
        return jsonify({"status": "failed", "pod": POD_NAME}), 500

    ORDERS_PROCESSED.labels(status="success").inc()
    return jsonify({"status": "success", "pod": POD_NAME}), 201


@app.route("/load/<int:n>")
def generate_load(n):
    """Convenience endpoint to generate n orders quickly for demo
    purposes (used when showing live Grafana dashboards / alerts)."""
    n = max(0, min(n, 500))
    results = {"success": 0, "failed": 0}
    fail_chance = float(os.environ.get("ORDER_FAILURE_RATE", "0.15"))
    for _ in range(n):
        if random.random() < fail_chance:
            ORDERS_PROCESSED.labels(status="failed").inc()
            results["failed"] += 1
        else:
            ORDERS_PROCESSED.labels(status="success").inc()
            results["success"] += 1
    return jsonify({"generated": n, "results": results})


@app.route("/metrics")
def metrics():
    return generate_latest(), 200, {"Content-Type": CONTENT_TYPE_LATEST}


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=5000)
