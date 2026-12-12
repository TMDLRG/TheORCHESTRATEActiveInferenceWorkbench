defmodule WorkbenchWeb.NotFoundError do
  @moduledoc """
  Raised from a LiveView `mount/3` for an id that does not exist, so the browser
  gets a real 404 (`WorkbenchWeb.ErrorHTML`) instead of a 200 "not found" page or
  a silent redirect (issue #137).
  """
  defexception [:message, plug_status: 404]
end
