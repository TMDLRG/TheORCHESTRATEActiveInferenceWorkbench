defmodule WorkbenchWeb.ChatLinksTest do
  use WorkbenchWeb.ConnCase, async: true
  alias WorkbenchWeb.ChatLinks

  test "agent slugs are URI-encoded so they cannot inject query/fragment delimiters (#84)" do
    url = ChatLinks.session_url(3, "s1", agent: "evil&lab=other#frag")
    assert url == "/learn/chat-bridge/session/3/s1?agent=evil%26lab%3Dother%23frag"
    assert ChatLinks.chapter_url(3, agent: "a b") =~ "?agent=a+b"
    assert %URI{query: q, fragment: nil} = URI.parse(url)
    assert URI.decode_query(q) == %{"agent" => "evil&lab=other#frag"}
  end

  describe "the chat bridge picks the tutor of the learner's path (#84)" do
    test "with no path chosen it is the real-world tutor", %{conn: conn} do
      body = conn |> get(ChatLinks.chapter_url(1)) |> html_response(200)
      assert body =~ "<code>aif-tutor-real</code>"
    end

    test "the suite_path cookie chooses the tutor", %{conn: conn} do
      body =
        conn
        |> put_req_cookie("suite_path", "kid")
        |> get(ChatLinks.chapter_url(1))
        |> html_response(200)

      assert body =~ "<code>aif-tutor-story</code>"
      refute body =~ "aif-tutor-real"
    end

    test "the path picked in this browser wins over an older cookie", %{conn: conn} do
      owner = "owner-84-#{System.unique_integer([:positive])}-abcdefgh"
      :ok = WorkbenchWeb.PathPrefs.put(owner, "derivation")

      body =
        conn
        |> Plug.Test.init_test_session(%{"owner_id" => owner})
        |> put_req_cookie("suite_path", "kid")
        |> get(ChatLinks.chapter_url(1))
        |> html_response(200)

      assert body =~ "<code>aif-tutor-derivation</code>"
      refute body =~ "aif-tutor-story"
    end

    test "an explicit ?agent= still wins", %{conn: conn} do
      body =
        conn
        |> put_req_cookie("suite_path", "kid")
        |> get(ChatLinks.chapter_url(1, agent: "aif-lab-bayes"))
        |> html_response(200)

      assert body =~ "<code>aif-lab-bayes</code>"
      refute body =~ "aif-tutor-story"
    end
  end
end
