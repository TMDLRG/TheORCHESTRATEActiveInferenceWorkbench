defmodule WorkbenchWeb.LearningLive.Chapter do
  @moduledoc """
  Chapter landing — lists the 3-5 sessions inside a chapter with per-session
  path-appropriate previews, podcast availability, linked labs, and progress
  markers.

  Route: `/learn/chapter/:num`  (num = 0 for the preface).
  """
  use WorkbenchWeb, :live_view

  alias WorkbenchWeb.Book.{Chapters, Sessions}

  @impl true
  def mount(%{"num" => num_str}, session, socket) do
    chapter = Chapters.get(num_str)

    if chapter do
      path =
        WorkbenchWeb.PathPrefs.resolve(
          socket.assigns[:owner_id],
          Map.get(session, "suite_path", "real")
        )

      sessions = Sessions.for_chapter(chapter.num)

      {:ok,
       socket
       |> assign(
         page_title: chapter.title,
         chapter: chapter,
         sessions: sessions,
         learning_path: path,
         prev_chapter: prev_chapter(chapter.num),
         next_chapter: next_chapter(chapter.num),
         qwen_page_type: :chapter,
         qwen_page_key: to_string(chapter.num),
         qwen_page_title: "Ch #{chapter.num} · " <> chapter.title
       )}
    else
      {:ok, push_navigate(socket, to: ~p"/learn")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div style="display:flex;align-items:center;gap:10px;margin-bottom:8px;">
      <.link navigate={~p"/learn"} style="color:#7dd3fc;font-size:12px;">← Learn</.link>
      <span style="color:#9cb0d6;font-size:12px;">·</span>
      <span style="color:#9cb0d6;font-size:12px;"><%= Chapters.part_label(@chapter.part) %></span>
    </div>
    <h1>
      <span style="color:#d8b56c;"><%= @chapter.icon %></span>&nbsp;
      <%= if @chapter.num > 0, do: "Chapter #{@chapter.num} · " %><%= @chapter.title %>
    </h1>
    <p style="color:#e8ecf1;max-width:860px;line-height:1.55;font-size:15px;">
      <%= @chapter.hero %>
    </p>
    <p style="color:#9cb0d6;max-width:860px;line-height:1.5;font-size:13px;">
      <%= @chapter.blurb %>
    </p>

    <div class="card" style="display:flex;flex-wrap:wrap;gap:18px;align-items:center;border-color:#d8b56c;">
      <div style="flex:1 1 300px;">
        <div style="font-size:12px;color:#9cb0d6;margin-bottom:4px;">Listen to the full chapter</div>
        <%!-- One <audio> element cannot play several <source>s in sequence (they are
             format fallbacks), so the parts form a playlist: on `ended` the next
             part is loaded and played (#35). --%>
        <audio
          id={"chapter-player-#{@chapter.num}"}
          phx-update="ignore"
          controls
          preload="none"
          style="width:100%;"
          src={"/book/audio/" <> hd(@chapter.podcasts)}
          data-playlist={Jason.encode!(Enum.map(@chapter.podcasts, &("/book/audio/" <> &1)))}
          data-captions={Jason.encode!(Enum.map(@chapter.podcasts, &(WorkbenchWeb.Book.Captions.track_url(&1) || "")))}
          data-part="0"
          onended="var l=JSON.parse(this.dataset.playlist),i=(+this.dataset.part||0)+1;if(i<l.length){this.dataset.part=i;this.src=l[i];this.play();var t=this.querySelector('track'),c=JSON.parse(this.dataset.captions||'[]')[i];if(t){if(c){t.src=c;t.track.mode='showing'}else{t.track.mode='disabled'}}var s=document.getElementById('part-label-'+this.id);if(s)s.textContent='Part '+(i+1)+' of '+l.length}"
        >
          <track
            :if={WorkbenchWeb.Book.Captions.track_url(hd(@chapter.podcasts))}
            kind="captions"
            srclang="en"
            label="English"
            src={WorkbenchWeb.Book.Captions.track_url(hd(@chapter.podcasts))}
          />
          Your browser does not support audio.
        </audio>
        <div
          :if={length(@chapter.podcasts) > 1}
          id={"part-label-chapter-player-#{@chapter.num}"}
          phx-update="ignore"
          style="font-size:11px;color:#9cb0d6;margin-top:2px;"
        >
          Part 1 of <%= length(@chapter.podcasts) %>
        </div>
      </div>
      <div style="flex:0 0 auto;">
        <button
          phx-click="narrate_chapter"
          phx-value-num={@chapter.num}
          class="btn"
          style="background:#d8b56c;border-color:#d8b56c;color:#1b1410;"
        >
          🔊 Narrate this chapter
        </button>
      </div>
      <div style="flex:0 0 auto;display:flex;gap:8px;flex-wrap:wrap;">
        <a
          href={WorkbenchWeb.ChatLinks.chapter_url(@chapter.num)}
          target="_blank"
          rel="noopener noreferrer"
          class="btn"
          title="Opens LibreChat in a new tab with this chapter's context."
        >
          💬 Full chat about this chapter
        </a>
        <a
          href={WorkbenchWeb.ChatLinks.chapter_url(@chapter.num, agent: "aif-ch" <> pad2(@chapter.num) <> "-" <> @chapter.slug)}
          target="_blank"
          rel="noopener noreferrer"
          class="btn"
          style="background:transparent;border:1px solid #d8b56c;color:#d8b56c;"
          title="Deep-links to the chapter-specific specialist agent."
        >
          🎓 Ask Ch <%= @chapter.num %> specialist
        </a>
      </div>
    </div>

    <h2 style="color:#d8b56c;"><%= length(@sessions) %> learning sessions</h2>
    <div class="grid-3">
      <%= for s <- @sessions do %>
        <div class="card" style="border-color:#263257;">
          <div style="font-size:11px;color:#9cb0d6;margin-bottom:3px;">
            Session <%= s.ordinal %> · <%= s.minutes %> min
          </div>
          <h3 style="margin:0 0 6px; color:#e3f2ff;"><%= s.title %></h3>
          <p style="font-size:12px;line-height:1.5;color:#e8ecf1;margin:0 0 10px;">
            <%= path_preview(s, @learning_path) %>
          </p>
          <%= if s.labs != [] do %>
            <div style="font-size:11px;color:#9cb0d6;margin-bottom:4px;">
              <span style="color:#d8b56c;">Labs:</span>
              <%= Enum.map_join(s.labs, ", ", & &1.slug) %>
            </div>
          <% end %>
          <%= if s.workbench != [] do %>
            <div style="font-size:11px;color:#9cb0d6;margin-bottom:8px;">
              <span style="color:#7dd3fc;">Workbench:</span>
              <%= for {wb, idx} <- Enum.with_index(s.workbench) do %><%= if idx > 0, do: ", " %><.link navigate={wb.route} style="color:#7dd3fc;text-decoration:underline;"><%= wb.label %></.link><% end %>
            </div>
          <% end %>
          <.link
            navigate={~p"/learn/session/#{@chapter.num}/#{s.slug}"}
            class="btn primary"
            style="background:#1d4ed8;border-color:#1d4ed8;color:white;font-size:12px;"
          >
            Open session →
          </.link>
        </div>
      <% end %>
    </div>

    <div style="margin-top:24px;display:flex;justify-content:space-between;gap:12px;">
      <%= if @prev_chapter do %>
        <.link navigate={~p"/learn/chapter/#{@prev_chapter.num}"} class="btn">
          ◀ <%= @prev_chapter.icon %> <%= @prev_chapter.title %>
        </.link>
      <% else %>
        <span></span>
      <% end %>
      <%= if @next_chapter do %>
        <.link navigate={~p"/learn/chapter/#{@next_chapter.num}"} class="btn primary">
          <%= @next_chapter.icon %> <%= @next_chapter.title %> ▶
        </.link>
      <% end %>
    </div>
    """
  end

  @impl true
  def handle_event("narrate_chapter", %{"num" => num}, socket) do
    {:noreply,
     push_event(socket, "narrate_chapter", %{num: WorkbenchWeb.Params.clamp_int(num, 0, 0, 99)})}
  end

  @impl true
  def handle_event("set_path", %{"path" => path}, socket)
      when path in ~w(kid real equation derivation) do
    WorkbenchWeb.PathPrefs.put(socket.assigns[:owner_id], path)

    {:noreply,
     socket
     |> push_event("suite_set_cookie", %{name: "suite_path", value: path})
     |> push_event("suite_chip_update", %{label: WorkbenchWeb.LearningCatalog.path_label(path)})
     |> assign(learning_path: path)}
  end

  # Malformed/unknown client events must never crash the view (issue #55).
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp path_preview(session, path) when is_binary(path),
    do: path_preview(session, WorkbenchWeb.SafeAtom.path(path))

  defp path_preview(session, path) when is_atom(path) do
    Map.get(session.path_text, path) || session.path_text.real || ""
  end

  defp prev_chapter(0), do: nil
  defp prev_chapter(n), do: Chapters.get(n - 1)

  defp next_chapter(10), do: nil
  defp next_chapter(n), do: Chapters.get(n + 1)

  # Two-digit chapter number for building the per-chapter specialist slug
  # (`aif-ch03-high-road`, `aif-ch10-unified-theory`).
  defp pad2(n) when n < 10, do: "0#{n}"
  defp pad2(n), do: Integer.to_string(n)
end
