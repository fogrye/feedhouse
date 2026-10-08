# Real goPodder integration test

From the repository root, with Docker running and an iPhone Simulator booted:

```sh
docker compose -f Tests/RealServer/compose.yml up -d
```

Open http://127.0.0.1:8080, create the initial admin account, then create an API key under **Account → API Keys**. The default `standard` role is sufficient. The test uses that key to create and delete a fresh sync login; don't use the web-admin password as the app's sync password.

```sh
FEEDHOUSE_REAL_SERVER_API_KEY='gp_...' python3 Tests/RealServer/run.py
```

The runner builds the app and runs only `RealGPodderServerUITests` against this real server. It selects a booted iPhone Simulator. Override with `FEEDHOUSE_TEST_DESTINATION` or `FEEDHOUSE_REAL_SERVER_URL` if needed. The local HTTP URL works with the Debug Simulator build, not a physical iPhone.

The app connects by merging the server's subscriptions and listening history with local state; there is no
server-wins option. After connecting, **Sync Now** exchanges incremental changes, while **Full Repair**
downloads complete server state and may use more battery and data. Automatic full repairs wait for external
power, but you can request one manually. The account remains configured when the server is unreachable:
local playback, queue, downloads and subscription changes continue without it. The test provisions a
disposable login, marks a local episode played, imports another episode's server-side action with Sync Now,
and deletes the login when finished. Do not point it at a personal sync account.

The sync server must use HTTPS on a physical iPhone; podcast feed and episode URLs in its
subscriptions or listening history may use HTTP. Full Repair accepts those historical URLs
without relaxing the server connection's HTTPS requirement.

Stop while retaining the admin account and API key with `docker compose -f Tests/RealServer/compose.yml down`. To start from scratch, use `docker compose -f Tests/RealServer/compose.yml down --volumes` instead; **that deletes this test stack's SQLite database, accounts, and API keys**.
