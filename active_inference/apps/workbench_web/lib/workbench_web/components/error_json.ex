defmodule WorkbenchWeb.ErrorJSON do
  @moduledoc "JSON error bodies for `/api/*` (issue #124): `{\"errors\": {\"detail\": \"Not Found\"}}`."

  @doc "Render `<status>.json` as `%{errors: %{detail: message}}`."
  @spec render(String.t(), map()) :: map()
  def render(template, _assigns) do
    %{errors: %{detail: Phoenix.Controller.status_message_from_template(template)}}
  end
end
