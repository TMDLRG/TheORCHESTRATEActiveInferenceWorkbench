defmodule WorkbenchWeb.GuideLive.Technical.Verification do
  @moduledoc """
  `/guide/technical/verification` — the "real honesty" page.

  Two sources, each with its own vocabulary:

    * the code manifest (`WorkbenchWeb.Docs.VerificationManifest`): verified
      by tests end-to-end, scaffolded, or uncertain;
    * the equation registry (`ActiveInferenceCore.Equations`): the record
      statuses of `ActiveInferenceCore.Equation.statuses/0`, counted per
      status and shown with the labels the `/equations` pages use.
  """
  use WorkbenchWeb, :live_view

  alias ActiveInferenceCore.{Equation, Equations}
  alias WorkbenchWeb.Docs.VerificationManifest

  @impl true
  def mount(_params, _session, socket) do
    manifest = VerificationManifest.all()
    manifest_counts = VerificationManifest.counts()
    equations = Equations.all()

    {:ok,
     assign(socket,
       page_title: "Verification",
       manifest: manifest,
       manifest_counts: manifest_counts,
       equation_rows: equation_rows(equations),
       equation_total: length(equations)
     )}
  end

  @doc """
  One row per registry status: `{status, meaning, count}`, in the order of
  `ActiveInferenceCore.Equation.statuses/0`. A status a record carries that
  the list does not document gets a row of its own, so no record goes uncounted.
  """
  @spec equation_rows([Equation.t()]) :: [{atom(), String.t(), non_neg_integer()}]
  def equation_rows(equations) do
    counts = Enum.frequencies_by(equations, & &1.verification_status)
    documented = Equation.statuses()

    undocumented =
      counts
      |> Map.keys()
      |> Enum.reject(&Keyword.has_key?(documented, &1))
      |> Enum.sort()
      |> Enum.map(&{&1, "Not a documented status."})

    for {status, meaning} <- documented ++ undocumented,
        do: {status, meaning, Map.get(counts, status, 0)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <h1>Verification</h1>
    <p style="color:#9cb0d6;max-width:780px;">
      Honesty manifest, from two sources with a vocabulary each. The code manifest
      says of an area of the code that it is <strong>verified</strong> (tested end-to-end),
      <strong>scaffolded</strong> (compiles and is wired) or <strong>uncertain</strong>
      (known gap). The equation registry gives every record one of the statuses below,
      with the labels the <.link navigate={~p"/equations"}>/equations</.link> pages use.
    </p>

    <div class="card">
      <h2>Code manifest rollup</h2>
      <table class="table">
        <thead><tr><th>Verified</th><th>Scaffolded</th><th>Uncertain</th></tr></thead>
        <tbody>
          <tr id="manifest-rollup">
            <td><%= @manifest_counts.verified %></td>
            <td><%= @manifest_counts.scaffolded %></td>
            <td><%= @manifest_counts.uncertain %></td>
          </tr>
        </tbody>
      </table>
    </div>

    <div class="card">
      <h2>Equation registry rollup</h2>
      <table class="table">
        <thead><tr><th>Status</th><th>Meaning</th><th>Equations</th></tr></thead>
        <tbody>
          <%= for {status, meaning, count} <- @equation_rows do %>
            <tr id={"equation-status-#{status}"}>
              <td><.tag value={status} /></td>
              <td><%= meaning %></td>
              <td class="count"><%= count %></td>
            </tr>
          <% end %>
          <tr id="equation-status-total">
            <td>All records</td>
            <td></td>
            <td class="count"><%= @equation_total %></td>
          </tr>
        </tbody>
      </table>
    </div>

    <div class="card">
      <h2>Code manifest</h2>
      <table class="table">
        <thead><tr><th>Area</th><th>Status</th><th>Evidence</th><th>Notes</th></tr></thead>
        <tbody>
          <%= for e <- @manifest do %>
            <tr>
              <td><%= e.area %></td>
              <td><%= e.status %></td>
              <td style="font-size:11px;"><code class="inline"><%= e.evidence %></code></td>
              <td><%= e.notes %></td>
            </tr>
          <% end %>
        </tbody>
      </table>
    </div>

    <p>
      For equation-level verification, see
      <.link navigate={~p"/equations"}>/equations</.link> — each equation page
      shows its <code class="inline">:verification_status</code> and notes.
    </p>

    <p>
      <.link navigate={~p"/guide/technical"}>← Technical reference</.link>
    </p>
    """
  end
end
