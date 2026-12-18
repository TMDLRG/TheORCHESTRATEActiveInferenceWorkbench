import Config

# ---------------------------------------------------------------------------
# runtime.exs
#
# Evaluated at release boot (and also at `mix phx.server` time in dev/test).
# Everything that must read environment variables at the moment the BEAM
# starts — secrets, hostnames, ports, persistence paths — belongs here.
#
# See:
#   * active_inference/Dockerfile        — container entrypoint is `bin/orcworkbench start`
#   * docker-compose.yml (repo root)     — sets the env vars below
#   * active_inference/config/prod.exs   — compile-time prod config (kept minimal)
# ---------------------------------------------------------------------------

# Compose passes unset variables as "".
if (origin = System.get_env("PHX_PUBLIC_ORIGIN")) not in [nil, ""] do
  config :workbench_web, :public_origin, String.trim_trailing(origin, "/")
end

# Redirect http to https. Only with an https PHX_PUBLIC_ORIGIN and a proxy that
# sets X-Forwarded-Proto.
config :workbench_web, :force_ssl, System.get_env("PHX_FORCE_SSL") in ["true", "1"]

# How long the tutor drawer (POST /api/uber-help) waits for the local model, in milliseconds.
# Default 45000. A model on a loaded CPU can need longer to read a page's context: on 18 December
# 2026 the first question of a session took 22 to 46 s with Qwen 3.6 at 3.5 to 7 tokens a second.
# A long wait holds one request slot (issue #163), so keep it as short as the model allows.
if (ms = System.get_env("UBER_HELP_TIMEOUT_MS")) not in [nil, ""] do
  case Integer.parse(ms) do
    {n, ""} when n >= 5_000 and n <= 300_000 ->
      config :workbench_web, :uber_help_timeout_ms, n

    _ ->
      raise "UBER_HELP_TIMEOUT_MS must be a whole number of milliseconds from 5000 to 300000, got #{inspect(ms)}"
  end
end

# The header in which YOUR proxy reports the client address (rate limits).
if (header = System.get_env("PHX_CLIENT_IP_HEADER")) not in [nil, ""] do
  config :workbench_web, :client_ip_header, header
end

if config_env() == :prod do
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      Generate one with: mix phx.gen.secret
      """

  # A publicly known or weak signing key lets anyone forge cookies/sessions
  # (issue #27). Refuse the documented placeholder and anything too short.
  if byte_size(secret_key_base) < 64 or
       String.contains?(String.downcase(secret_key_base), ["replace-me", "changeme", "change-me"]) do
    raise """
    SECRET_KEY_BASE is a placeholder or shorter than 64 bytes.
    Generate a real one with: mix phx.gen.secret
    """
  end

  host = System.get_env("PHX_HOST") || "localhost"
  port = String.to_integer(System.get_env("PORT") || "4000")

  config :workbench_web, WorkbenchWeb.Endpoint,
    url: [host: host, port: 80, scheme: "http"],
    http: [
      # bind to all interfaces so the container exposes the port
      ip: {0, 0, 0, 0, 0, 0, 0, 0},
      port: port
    ],
    secret_key_base: secret_key_base,
    server: true

  # Mnesia on-disk event log. `:mnesia, :dir` must be a charlist, not a
  # binary — the Erlang mnesia app does not accept strings.
  mnesia_dir = System.get_env("MNESIA_DIR") || "/data/mnesia"
  File.mkdir_p!(mnesia_dir)
  config :mnesia, dir: String.to_charlist(mnesia_dir)
end
