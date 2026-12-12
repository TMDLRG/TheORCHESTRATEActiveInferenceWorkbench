defmodule WorkbenchWeb.ErrorHTML do
  @moduledoc "Plain, self-contained error pages (no layout: the app may be what failed)."
  use WorkbenchWeb, :html

  @doc "Render `<status>.html`."
  def render(template, _assigns) do
    message = Phoenix.Controller.status_message_from_template(template)
    assigns = %{message: message, status: template |> String.split(".") |> hd()}

    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1.0" />
        <title><%= @message %></title>
      </head>
      <body style="background:#0b1020;color:#e8ecf1;font-family:ui-monospace,Menlo,monospace;padding:48px 24px;">
        <main>
          <h1><%= @status %> <%= @message %></h1>
          <p :if={@status == "404"}>This page, recipe or equation does not exist.</p>
          <p>
            <a href="/" style="color:#7dd3fc;">Overview</a> ·
            <a href="/cookbook" style="color:#7dd3fc;">Cookbook</a> ·
            <a href="/equations" style="color:#7dd3fc;">Equations</a> ·
            <a href="/learn" style="color:#7dd3fc;">Learn</a>
          </p>
        </main>
      </body>
    </html>
    """
  end
end
