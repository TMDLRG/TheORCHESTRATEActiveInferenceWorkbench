// Safe, minimal markdown renderer for Qwen assistant replies (issue #44).
//
// Model output is untrusted: it may be influenced by page content or the
// prompt. Everything is HTML-escaped first (including quotes, so values are
// safe inside attributes), and link targets are allow-listed to http(s) and
// same-origin absolute paths. `javascript:`, `data:`, protocol-relative
// (`//host`) and anything else is rendered as plain text, never as a link.
(function (root) {
  function escapeHtml(s) {
    return String(s == null ? "" : s)
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;")
      .replace(/'/g, "&#39;");
  }

  // `href` here is already HTML-escaped; decode only for the scheme test.
  function safeHref(escapedHref) {
    const raw = escapedHref
      .replace(/&quot;/g, '"')
      .replace(/&#39;/g, "'")
      .replace(/&lt;/g, "<")
      .replace(/&gt;/g, ">")
      .replace(/&amp;/g, "&");
    if (/^https?:\/\/[^\s"'<>`]+$/i.test(raw)) return { ok: true, external: true };
    if (/^\/(?!\/)[^\s"'<>`\\]*$/.test(raw)) return { ok: true, external: false };
    return { ok: false };
  }

  function render(s) {
    if (!s) return "";
    let out = escapeHtml(s);
    out = out.replace(/`([^`]+)`/g, "<code>$1</code>");
    out = out.replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>");
    out = out.replace(/\[([^\]]+)\]\(([^)\s]+)\)/g, function (_m, label, href) {
      const v = safeHref(href);
      if (!v.ok) return label; // not a permitted link target: plain text
      const target = v.external ? ' target="_blank" rel="noopener noreferrer"' : "";
      return '<a href="' + href + '"' + target + ">" + label + "</a>";
    });
    return out.replace(/\n\n/g, "<br><br>").replace(/\n/g, "<br>");
  }

  const api = { escape: escapeHtml, render: render };
  root.QwenMarkdown = api;
  if (typeof module !== "undefined" && module.exports) module.exports = api;
})(typeof window !== "undefined" ? window : globalThis);
