defmodule WorkbenchWeb.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    # Plan §11.5 — bus + event log live in the `world_models` umbrella app
    # (apps/world_models); workbench_web just boots the Phoenix stack.
    children = [
      {Phoenix.PubSub, name: WorkbenchWeb.PubSub},
      WorkbenchWeb.Endpoint,
      {Registry, keys: :unique, name: WorkbenchWeb.Episode.Registry},
      # agent_id -> attached Episode: at most one Episode drives an agent (#41).
      {Registry, keys: :unique, name: WorkbenchWeb.Episode.Leases},
      # session_id -> owner_id; gates /studio/run/:id (issue #43).
      WorkbenchWeb.RunOwners,
      # Per-owner rate + concurrency limits for /api/uber-help and /speech/*.
      WorkbenchWeb.RateLimit,
      # Keeps LibreChat ACL grants in sync with the seeded workshop catalogue
      # so every user (including freshly-registered ones) sees every agent +
      # prompt group without a manual re-seed.  Set
      # WORKSHOP_GRANTS_WATCHER=false to disable.
      WorkbenchWeb.LibreChatGrantsWatcher
    ]

    opts = [strategy: :one_for_one, name: WorkbenchWeb.Supervisor]

    with {:ok, sup} <- Supervisor.start_link(children, opts) do
      WorkbenchWeb.KbPaths.assert_available!()
      WorkbenchWeb.Origin.warn_if_unset()
      # Issue #41: persisted `:live` rows whose process died with the last VM
      # must not survive a restart.
      Task.start(&reconcile_runtime/0)
      {:ok, sup}
    end
  end

  @doc false
  def reconcile_runtime do
    _ = AgentPlane.Instances.reconcile_orphans()
    _ = WorldModels.AgentRegistry.reconcile_live(&AgentPlane.Runtime.whereis/1)
    :ok
  catch
    _, _ -> :ok
  end

  @impl true
  def config_change(changed, _new, removed) do
    WorkbenchWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
