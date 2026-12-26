// The site may be served from a subpath (a fork's project Pages), so paths
// that start at the site root get the configured base in front. Everything else
// ("https:", "//host", "data:", "#x", "?x") already says where it goes.
function siteURL(path, base = globalThis.siteBase || "/") {
  return /^\/(?!\/)/.test(path) ? base.replace(/\/+$/, "") + path : path;
}
