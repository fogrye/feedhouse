# Real goPodder integration test

From the repository root, with Docker running and an iPhone Simulator booted:

```sh
docker compose -f Tests/RealServer/compose.yml up -d
```

Open http://127.0.0.1:8080, create the initial admin account, then create an API key under **Account → API Keys**. The default `standard` role is sufficient. The test uses that key to create and delete a fresh sync login; don't use the web-admin password as the app's sync password.

```sh
PODKNOT_REAL_SERVER_API_KEY='gp_...' python3 Tests/RealServer/run.py
```

The runner builds the app and runs only `RealGPodderServerUITests` against this real server. It selects a booted iPhone Simulator. Override with `PODKNOT_TEST_DESTINATION` or `PODKNOT_REAL_SERVER_URL` if needed. The local HTTP URL works with the Debug Simulator build, not a physical iPhone.

Stop while retaining the admin account and API key with `docker compose -f Tests/RealServer/compose.yml down`. To start from scratch, use `docker compose -f Tests/RealServer/compose.yml down --volumes` instead; **that deletes this test stack's SQLite database, accounts, and API keys**.
