defmodule WorkbenchWeb.ChatLinksTest do
  use ExUnit.Case, async: true
  alias WorkbenchWeb.ChatLinks

  test "agent slugs are URI-encoded so they cannot inject query/fragment delimiters (#84)" do
    url = ChatLinks.session_url(3, "s1", agent: "evil&lab=other#frag")
    assert url == "/learn/chat-bridge/session/3/s1?agent=evil%26lab%3Dother%23frag"
    assert ChatLinks.chapter_url(3, agent: "a b") =~ "?agent=a+b"
    assert %URI{query: q, fragment: nil} = URI.parse(url)
    assert URI.decode_query(q) == %{"agent" => "evil&lab=other#frag"}
  end
end
