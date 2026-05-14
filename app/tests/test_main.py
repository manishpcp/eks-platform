import pytest
from fastapi.testclient import TestClient
from app.main import app


def test_health(client):
    response = client.get("/health")
    assert response.status_code == 200
    assert response.json()["status"] == "healthy"


def test_live(client):
    response = client.get("/live")
    assert response.status_code == 200
    assert response.json()["status"] == "alive"


def test_version(client):
    response = client.get("/version")
    assert response.status_code == 200
    assert "version" in response.json()
    assert "environment" in response.json()


def test_read_items_empty(client):
    response = client.get("/items/")
    assert response.status_code == 200
    assert response.json() == []


def test_create_item(client):
    response = client.post("/items/", json={"name": "Test Item", "description": "Test description"})
    assert response.status_code == 201
    data = response.json()
    assert data["name"] == "Test Item"
    assert data["description"] == "Test description"
    assert "id" in data