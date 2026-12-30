from uuid import uuid4

from fastapi.testclient import TestClient

from parallax.api import make_app


def test_workouts_are_local_fresh_and_bounded(tmp_path, monkeypatch):
    key = "y" * 44
    app = make_app(tmp_path, key)
    path = "/v1/workouts"
    params = {"start": "2032-01-01", "end": "2033-01-01"}
    with TestClient(app, headers={"Authorization": "Bearer " + key}) as client:
        assert client.get(path, params=params, headers={"Authorization": ""}).status_code == 401
        for end in ("2031-12-31", "2032-01-01", "2033-01-02", "2032-02-30"):
            assert client.get(path, params={**params, "end": end}).status_code == 422
        monkeypatch.setattr(app.state.store, "dates", lambda *_: 1 / 0)
        assert client.get(path, params=params).json() == []
        saved = []
        for day in ("2031-12-31", "2032-01-01", "2032-01-01", "2032-12-31", "2033-01-01"):
            data = {
                "id": str(uuid4()),
                "day": day,
                "name": "Circuit",
                "duration": 600,
                "sets": [{"exercise": "Row", "amount": 8, "unit": "reps", "weight": 10}],
            }
            result = client.post(path, json=data)
            assert result.status_code == 200
            saved.append(result.json())
        app.state.store.put([{**saved[1], "kind": "event", "id": "other"}])
        history = client.get(path, params=params)
        assert history.headers["cache-control"] == "no-store"
        assert history.json() == sorted(saved[1:4], key=lambda x: (x["date"], x["id"]))
        assert client.delete("/v1/notes/" + saved[3]["id"]).status_code == 204
        assert len(client.get(path, params=params).json()) == 2
