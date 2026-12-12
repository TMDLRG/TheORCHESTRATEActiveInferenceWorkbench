import Config

config :workbench_web, WorkbenchWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "active-inference-workbench-test-secret-key-base-1234567890-1234567890-123456",
  server: false

# Plan §12 Phase 2 — tests own the Mnesia lifecycle via WorldModels.MnesiaCase;
# skip the auto-boot so existing tests (mvp_maze, smoke, golden) don't create
# a stray schema in the repo root.
config :world_models, :auto_start_event_log, false

# Fixed port for the stub voice upstream used by speech_controller_token_test.
config :workbench_web, :voice_http_port, 17712

# The LibreChat grants watcher shells out to Python/Docker; never in tests.
config :workbench_web, :grants_watcher, false

config :logger, level: :warning
config :phoenix, :plug_init_mode, :runtime

# LiveView 1.x warns about forms with phx-change but no id (form recovery).
# Treat as an error so a new form cannot reintroduce it (#104).
config :phoenix_live_view, :test_warnings, missing_form_id: :raise
