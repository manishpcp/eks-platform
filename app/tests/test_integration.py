import pytest
from fastapi.testclient import TestClient
from app.main import app


def test_item_crud_flow(client):
    response = client.post("/items/", json={"name": "Integration Test", "description": "Integration test"})
    assert response.status_code == 201
    item_id = response.json()["id"]

    response = client.get(f"/items/{item_id}")
    assert response.status_code == 200
    assert response.json()["name"] == "Integration Test"

    response = client.put(f"/items/{item_id}", json={"name": "Updated Item"})
    assert response.status_code == 200
    assert response.json()["name"] == "Updated Item"

    response = client.delete(f"/items/{item_id}")
    assert response.status_code == 200

    response = client.get(f"/items/{item_id}")
    assert response.status_code == 404


def test_ready_endpoint(client):
    response = client.get("/ready")
    assert response.status_code in [200, 503]