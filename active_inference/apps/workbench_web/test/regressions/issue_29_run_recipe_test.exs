defmodule WorkbenchWeb.Regressions.Issue29RunRecipeTest do
  @moduledoc """
  #29 item 6: GET /studio/run_recipe changed state (any page could embed it as
  an <img>) and raised a 500 on unknown worlds.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest

  alias WorkbenchWeb.{ActiveRuns, Cookbook.Loader}
  alias WorldModels.{EventLog.Setup, Seeds}

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: [29]

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    slug = Loader.list() |> hd() |> Map.fetch!("slug")
    %{slug: slug}
  end

  test "GET shows a confirmation page and starts nothing", %{slug: slug} do
    before = ActiveRuns.count()
    conn = get(build_conn(), "/studio/run_recipe", %{"recipe" => slug})
    body = html_response(conn, 200)

    assert body =~ ~s(method="post")
    assert body =~ "_csrf_token"
    assert ActiveRuns.count() == before
  end

  test "an unknown world is a 404, not a 500", %{slug: slug} do
    conn =
      get(build_conn(), "/studio/run_recipe", %{
        "recipe" => slug,
        "world" => "zzz_not_a_world_#{System.unique_integer([:positive])}"
      })

    assert conn.status == 404
  end

  test "POST without a CSRF token is rejected", %{slug: slug} do
    conn = build_conn() |> Plug.Conn.put_private(:plug_skip_csrf_protection, false)

    assert_raise Plug.CSRFProtection.InvalidCSRFTokenError, fn ->
      post(conn, "/studio/run_recipe", %{"recipe" => slug})
    end
  end

  # The real claim pipeline (#43/#116): a valid POST starts a tracked agent AND
  # records the browser's owner as its owner, so another browser is refused.
  test "a valid POST claims the started agent and run for the posting owner", %{slug: slug} do
    owner = "owner-run-recipe-0123456789abcdef"
    other = "owner-other-0123456789abcdef-xyz"
    csrf = Plug.CSRFProtection.get_csrf_token()
    state = Plug.CSRFProtection.dump_state()

    conn =
      build_conn()
      |> Plug.Test.init_test_session(%{"owner_id" => owner, "_csrf_token" => state})
      |> post("/studio/run_recipe", %{"_csrf_token" => csrf, "recipe" => slug})

    assert redirected_to(conn) =~ "/studio/run/"
    "/studio/run/" <> session_id = redirected_to(conn)

    assert WorkbenchWeb.RunOwners.owner?(session_id, owner)
    refute WorkbenchWeb.RunOwners.owner?(session_id, other)

    [agent_id] = WorkbenchWeb.RunOwners.agent_ids_for(owner)
    assert WorkbenchWeb.RunOwners.agent_owner?(agent_id, owner)
    refute WorkbenchWeb.RunOwners.agent_owner?(agent_id, other)
  end
end
