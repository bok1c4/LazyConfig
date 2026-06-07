-- Neovim 0.12 compatibility shim for nvim-treesitter's (archived) `master` branch.
--
-- In Neovim 0.12 the treesitter query-match API changed: directive/predicate
-- handlers now ALWAYS receive a *list* of captured nodes per capture
--   `match: table<integer, TSNode[]>`
-- (see :help vim.treesitter.query.add_directive). The `all = false` option the
-- master branch relied on to get a single node was removed, so nvim-treesitter's
-- handlers in `query_predicates.lua` end up calling `node:range()` / `node:type()`
-- on a plain Lua table and crash with:
--   .../vim/treesitter.lua: attempt to call method 'range' (a nil value)
--
-- This surfaces anywhere injections/predicates run: markdown code-block
-- highlighting, HTML `<script type=...>` injections, and nvim-ts-autotag's
-- InsertLeave parse (the originally reported error). The `master` branch is
-- archived and will not be patched upstream, so we re-register the affected
-- handlers here in a 0.12-safe way.

local function patch()
  local query = require("vim.treesitter.query")
  local opts = { force = true }

  -- Extract a single node from a (list-shaped, in 0.12) match entry. TSNodes are
  -- userdata, so only unwrap actual tables; mirror legacy `all = false` semantics
  -- by taking the last node. Works on older Neovim too (entry already a node).
  local function node_at(match, id)
    local node = match[id]
    if type(node) == "table" then
      node = node[#node]
    end
    return node
  end

  local html_script_type_languages = {
    ["importmap"] = "json",
    ["module"] = "javascript",
    ["application/ecmascript"] = "javascript",
    ["text/ecmascript"] = "javascript",
  }

  local non_filetype_match_injection_language_aliases = {
    ex = "elixir",
    pl = "perl",
    sh = "bash",
    uxn = "uxntal",
    ts = "typescript",
  }

  local function get_parser_from_markdown_info_string(injection_alias)
    local match = vim.filetype.match({ filename = "a." .. injection_alias })
    return match or non_filetype_match_injection_language_aliases[injection_alias] or injection_alias
  end

  local function valid_args(name, pred, count, strict_count)
    local arg_count = #pred - 1
    if strict_count then
      if arg_count ~= count then
        vim.api.nvim_echo({ { string.format("%s must have exactly %d arguments", name, count), "ErrorMsg" } }, true, {})
        return false
      end
    elseif arg_count < count then
      vim.api.nvim_echo({ { string.format("%s must have at least %d arguments", name, count), "ErrorMsg" } }, true, {})
      return false
    end
    return true
  end

  -- Predicates ---------------------------------------------------------------

  query.add_predicate("nth?", function(match, _pattern, _bufnr, pred)
    if not valid_args("nth?", pred, 2, true) then
      return
    end
    local node = node_at(match, pred[2])
    local n = tonumber(pred[3])
    if node and node:parent() and node:parent():named_child_count() > n then
      return node:parent():named_child(n) == node
    end
    return false
  end, opts)

  query.add_predicate("is?", function(match, _pattern, bufnr, pred)
    if not valid_args("is?", pred, 2) then
      return
    end
    local locals = require("nvim-treesitter.locals")
    local node = node_at(match, pred[2])
    local types = { unpack(pred, 3) }
    if not node then
      return true
    end
    local _, _, kind = locals.find_definition(node, bufnr)
    return vim.tbl_contains(types, kind)
  end, opts)

  query.add_predicate("kind-eq?", function(match, _pattern, _bufnr, pred)
    if not valid_args(pred[1], pred, 2) then
      return
    end
    local node = node_at(match, pred[2])
    local types = { unpack(pred, 3) }
    if not node then
      return true
    end
    return vim.tbl_contains(types, node:type())
  end, opts)

  -- Directives ---------------------------------------------------------------

  query.add_directive("set-lang-from-mimetype!", function(match, _, bufnr, pred, metadata)
    local node = node_at(match, pred[2])
    if not node then
      return
    end
    local type_attr_value = vim.treesitter.get_node_text(node, bufnr)
    local configured = html_script_type_languages[type_attr_value]
    if configured then
      metadata["injection.language"] = configured
    else
      local parts = vim.split(type_attr_value, "/", {})
      metadata["injection.language"] = parts[#parts]
    end
  end, opts)

  query.add_directive("set-lang-from-info-string!", function(match, _, bufnr, pred, metadata)
    local node = node_at(match, pred[2])
    if not node then
      return
    end
    local injection_alias = vim.treesitter.get_node_text(node, bufnr):lower()
    metadata["injection.language"] = get_parser_from_markdown_info_string(injection_alias)
  end, opts)

  query.add_directive("downcase!", function(match, _, bufnr, pred, metadata)
    local id = pred[2]
    local node = node_at(match, id)
    if not node then
      return
    end
    local text = vim.treesitter.get_node_text(node, bufnr, { metadata = metadata[id] }) or ""
    if not metadata[id] then
      metadata[id] = {}
    end
    metadata[id].text = string.lower(text)
  end, opts)
end

return {
  "nvim-treesitter/nvim-treesitter",
  opts = function(_, opts)
    -- Ensure nvim-treesitter has registered its (broken) handlers first, then
    -- override them. require() is cached, so this won't re-register afterwards.
    pcall(require, "nvim-treesitter.query_predicates")
    pcall(patch)
    return opts
  end,
}
