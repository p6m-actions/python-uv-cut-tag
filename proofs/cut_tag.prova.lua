-- Proofs for scripts/cut-tag.sh and the steps in action.yml that run it.
--
-- Each proof builds a bare "origin" and a clone of it (the workflow's checkout), runs the script
-- in the clone with HOME set to a scratch directory and fakes first on PATH, and reads the outcome
-- from origin. PATH is otherwise only the system directories, so the script sees no real uv.
--   uv    `uv version` prints "NAME VERSION" from ./pyproject.toml; `uv version --bump LEVEL`
--         bumps it there, as uv does; `uv --version` prints a uv version. Every call is recorded.
--   curl  records its arguments and prints an installer that, piped to sh, puts the fake uv in
--         $HOME/.local/bin
--
-- CUT_TAG_SCRIPT points the suite at another copy of the script (to see a proof go red against a
-- broken version).

local SCRIPT = os.getenv("CUT_TAG_SCRIPT") or (prova.root .. "/scripts/cut-tag.sh")
local D = "docs/design/cut-tag.md#"

-- Hermetic git: no user or system config (signing, hooks, default branch), a fixed identity.
local GIT_ENV = {
  GIT_CONFIG_GLOBAL = "/dev/null",
  GIT_CONFIG_NOSYSTEM = "1",
  GIT_AUTHOR_NAME = "prova",
  GIT_AUTHOR_EMAIL = "prova@example.invalid",
  GIT_COMMITTER_NAME = "prova",
  GIT_COMMITTER_EMAIL = "prova@example.invalid",
}

local FAKE_UV = [=[#!/usr/bin/env bash
( IFS=$'\037'; printf 'uv\037%s\037%s\n' "$PWD" "$*" ) >> "$FAKE_LOG"
if [ "$1" = "--version" ]; then echo "uv 0.5.11 (fake)"; exit 0; fi
[ "$1" = "version" ] || { echo "fake uv: unsupported: $*" >&2; exit 2; }
[ -f pyproject.toml ] || { echo "error: No pyproject.toml found in current directory" >&2; exit 2; }
name=$(sed -n 's/^name = "\(.*\)"$/\1/p' pyproject.toml | head -n 1)
cur=$(sed -n 's/^version = "\(.*\)"$/\1/p' pyproject.toml | head -n 1)
if [ "${2:-}" = "--bump" ]; then
  IFS=. read -r ma mi pa <<< "$cur"
  case "${3:-}" in
    major) new="$((ma + 1)).0.0" ;;
    minor) new="$ma.$((mi + 1)).0" ;;
    patch) new="$ma.$mi.$((pa + 1))" ;;
    *) echo "error: invalid value '${3:-}' for '--bump'" >&2; exit 2 ;;
  esac
  sed "s/^version = \".*\"$/version = \"$new\"/" pyproject.toml > pyproject.toml.tmp
  mv pyproject.toml.tmp pyproject.toml
  echo "$name $cur => $new"
else
  echo "$name $cur"
fi
]=]

local FAKE_CURL = [=[#!/usr/bin/env bash
( IFS=$'\037'; printf 'curl\037%s\n' "$*" ) >> "$FAKE_LOG"
printf 'mkdir -p "$HOME/.local/bin"\ncp "%s" "$HOME/.local/bin/uv"\n' "$FAKE_UV_SOURCE"
]=]

local function git(dir, args)
  local argv = { "git", "-C", dir }
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  return shell.run(argv, { env = GIT_ENV, check = true }).stdout
end

local function trim(s) return (s:gsub("%s+$", "")) end

local function lines(s)
  local out = {}
  for l in (s or ""):gmatch("[^\n]+") do out[#out + 1] = l end
  return out
end

local function split(s, sep)
  local out = {}
  for field in (s .. sep):gmatch("(.-)" .. sep) do out[#out + 1] = field end
  return out
end

local function exe(path, body)
  fs.write(path, body)
  shell.run({ "chmod", "+x", path }, { check = true })
end

local function pyproject(version)
  return "[project]\nname = \"demo\"\nversion = \"" .. version .. "\"\n"
end

-- A repository world: origin, the workflow's checkout, a scratch HOME and the fakes.
-- opts.version: the version pyproject.toml starts at (default 1.2.3); opts.path: where it lives
-- in the repository (default pyproject.toml); opts.uv: false to leave uv off PATH.
local function world(t, opts)
  opts = opts or {}
  local root = t:tempdir(opts.name or "world")
  local w = { root = root, origin = root .. "/origin.git", work = root .. "/work",
    home = root .. "/home", bin = root .. "/bin", log = root .. "/fakes.log", uv_src = root .. "/uv-src" }
  fs.mkdir(w.home)
  fs.mkdir(w.bin)
  exe(w.uv_src, FAKE_UV)
  exe(w.bin .. "/curl", FAKE_CURL)
  if opts.uv ~= false then exe(w.bin .. "/uv", FAKE_UV) end
  fs.write(w.log, "")

  local path = opts.path or "pyproject.toml"
  shell.run({ "git", "init", "-q", "--bare", "-b", "main", w.origin }, { env = GIT_ENV, check = true })
  local seed = root .. "/seed"
  shell.run({ "git", "init", "-q", "-b", "main", seed }, { env = GIT_ENV, check = true })
  local dir = path:match("^(.*)/[^/]+$")
  if dir then fs.mkdir(seed .. "/" .. dir) end
  fs.write(seed .. "/" .. path, pyproject(opts.version or "1.2.3"))
  git(seed, { "add", "-A" })
  git(seed, { "commit", "-q", "-m", "seed" })
  git(seed, { "remote", "add", "origin", w.origin })
  git(seed, { "push", "-q", "origin", "main" })
  shell.run({ "git", "clone", "-q", w.origin, w.work }, { env = GIT_ENV, check = true })

  -- Run one phase in the checkout. env: INPUT_* overrides.
  function w.run(phase, env)
    local output, ghpath = root .. "/github_output", root .. "/github_path"
    fs.write(output, "")
    fs.write(ghpath, "")
    local e = { PATH = w.bin .. ":/usr/bin:/bin", HOME = w.home, GITHUB_OUTPUT = output,
      GITHUB_PATH = ghpath, FAKE_LOG = w.log, FAKE_UV_SOURCE = w.uv_src }
    for k, v in pairs(GIT_ENV) do e[k] = v end
    for k, v in pairs(env or {}) do e[k] = v end
    local r = shell.run({ "bash", SCRIPT, phase }, { cwd = w.work, env = e, merge_stderr = true, timeout = "60s" })
    local out = {}
    for _, l in ipairs(lines(fs.read(output))) do
      local k, v = l:match("^([%w_]+)=(.*)$")
      if k then out[k] = v end
    end
    return { code = r.code, log = r.stdout, out = out, output = fs.read(output), path = fs.read(ghpath) }
  end

  function w.calls(tool)
    local out = {}
    for _, l in ipairs(lines(fs.read(w.log))) do
      -- { tool, args } for curl; { tool, dir, args } for uv, args joined by spaces.
      local c = split(l, "\31")
      local first = tool == "uv" and 3 or 2
      if c[1] == tool then
        local rec = {}
        for i = 1, first - 1 do rec[i] = c[i] end
        rec[first] = table.concat(c, " ", first)
        out[#out + 1] = rec
      end
    end
    return out
  end

  function w.origin_tags() return lines(git(w.origin, { "tag", "-l" })) end
  function w.origin_main() return trim(git(w.origin, { "rev-parse", "main" })) end
  function w.origin_file(p) return git(w.origin, { "show", "main:" .. p }) end

  return w
end

local function opts(covers)
  return { requires = { "bash", "git" }, covers = covers }
end

-- ── the steps ────────────────────────────────────────────────────────────────────────────────

prova.test("action.yml exchanges the token, installs uv, then bumps", opts({ D .. "steps-wired" }), function(t)
  local action = fs.read(prova.root .. "/action.yml")
  local names = {}
  for name in action:gmatch("\n    %- name: ([^\n]+)") do names[#names + 1] = name end
  t:expect(table.concat(names, " | ")):equals("Token Exchange | Install UV | Bump Version and Create Tag")
  t:expect(action):contains("uses: p6m-actions/token-exchange@v2")
  local order = {}
  for phase in action:gmatch('scripts/cut%-tag%.sh" (%a+)') do order[#order + 1] = phase end
  t:expect(table.concat(order, " ")):equals("install bump")
  for run in action:gmatch("run: ([^\n]+)") do
    t:expect(run, "a run line interpolates an expression"):never():contains("${{")
  end
  t:expect(action, "no multi-line run block"):never():contains("run: |")
  t:expect(action):contains("INPUT_VERSION_LEVEL: ${{ inputs.version-level }}")
  t:expect(action):contains("INPUT_PYPROJECT_PATH: ${{ inputs.pyproject-path }}")
  t:expect(action):contains("value: ${{ steps.version.outputs.version }}")
  t:expect(action):contains("value: ${{ steps.version.outputs.tag }}")
  t:expect(action):contains("- name: Bump Version and Create Tag\n      id: version")
end)

-- ── installing uv ────────────────────────────────────────────────────────────────────────────

prova.test("uv absent: the installer runs, ~/.local/bin joins PATH, uv --version runs", opts({ D .. "uv-installed-when-absent" }), function(t)
  local w = world(t, { uv = false })
  local r = w.run("install")
  t:expect(r.code, r.log):equals(0)
  local curls = w.calls("curl")
  t:expect(#curls):equals(1)
  t:expect(curls[1][2]):equals("-LsSf https://astral.sh/uv/install.sh")
  t:expect(w.home .. "/.local/bin/uv"):is_file()
  t:expect(r.path):equals(w.home .. "/.local/bin\n")
  local uvs = w.calls("uv")
  t:expect(#uvs, "uv --version ran"):equals(1)
  t:expect(uvs[1][3]):equals("--version")
end)

prova.test("uv present: nothing installed, uv --version runs", opts({ D .. "uv-installed-when-absent" }), function(t)
  local w = world(t)
  local r = w.run("install")
  t:expect(r.code, r.log):equals(0)
  t:expect(#w.calls("curl")):equals(0)
  t:expect(r.path):equals("")
  t:expect(r.log):contains("uv 0.5.11")
end)

prova.test("a uv that can't run fails the install step", opts({ D .. "uv-installed-when-absent" }), function(t)
  local w = world(t)
  exe(w.bin .. "/uv", "#!/usr/bin/env bash\nexit 1\n")
  t:expect(w.run("install").code):never():equals(0)
end)

-- ── the bump ─────────────────────────────────────────────────────────────────────────────────

prova.test("each level bumps its part; patch is the default", opts({ D .. "bump-level" }), function(t)
  local cases = { { nil, "1.2.4" }, { "patch", "1.2.4" }, { "minor", "1.3.0" }, { "major", "2.0.0" } }
  for i, c in ipairs(cases) do
    local w = world(t, { name = "level" .. i })
    local r = w.run("bump", { INPUT_VERSION_LEVEL = c[1] })
    t:expect(r.code, r.log):equals(0)
    t:expect(r.out.version, tostring(c[1])):equals(c[2])
    t:expect(r.log):contains("Current version: 1.2.3")
    t:expect(r.log):contains("New version: " .. c[2])
    local bumps = {}
    for _, call in ipairs(w.calls("uv")) do bumps[#bumps + 1] = call[3] end
    t:expect(table.concat(bumps, " | ")):equals("version | version --bump " .. (c[1] or "patch") .. " | version")
  end
end)

prova.test("an invalid level fails before anything changes", opts({ D .. "invalid-level-refused" }), function(t)
  local w = world(t)
  local before = w.origin_main()
  local r = w.run("bump", { INPUT_VERSION_LEVEL = "prerelease" })
  t:expect(r.code):equals(1)
  t:expect(r.log):contains("Error: Invalid version-level. Must be 'patch', 'minor', or 'major'")
  t:expect(r.output):equals("")
  t:expect(#w.origin_tags()):equals(0)
  t:expect(w.origin_main()):equals(before)
  t:expect(fs.read(w.work .. "/pyproject.toml")):equals(pyproject("1.2.3"))
end)

prova.test("a pyproject-path naming no file fails before anything changes", opts({ D .. "missing-pyproject-refused" }), function(t)
  local w = world(t)
  local before = w.origin_main()
  local r = w.run("bump", { INPUT_PYPROJECT_PATH = "nope/pyproject.toml" })
  t:expect(r.code):equals(1)
  t:expect(r.log):contains("Error: pyproject.toml not found at nope/pyproject.toml")
  t:expect(#w.calls("uv"), "uv was run"):equals(0)
  t:expect(#w.origin_tags()):equals(0)
  t:expect(w.origin_main()):equals(before)
end)

-- ── what it commits, tags and pushes ─────────────────────────────────────────────────────────

prova.test("version and tag outputs", opts({ D .. "outputs" }), function(t)
  local w = world(t, { version = "0.9.9" })
  local r = w.run("bump", { INPUT_VERSION_LEVEL = "minor" })
  t:expect(r.code, r.log):equals(0)
  t:expect(r.output):equals("version=0.10.0\ntag=v0.10.0\n")
end)

prova.test("the bump is committed, tagged on that commit, and both pushed", opts({ D .. "commit-tag-push" }), function(t)
  local w = world(t)
  -- Something else in the checkout (a build output, a stray file) stays out of the commit.
  fs.write(w.work .. "/stray.txt", "not part of the release\n")
  local r = w.run("bump", {})
  t:expect(r.code, r.log):equals(0)
  t:expect(table.concat(w.origin_tags(), " ")):equals("v1.2.4")
  t:expect(w.origin_file("pyproject.toml")):equals(pyproject("1.2.4"))
  t:expect(trim(git(w.origin, { "log", "-1", "--format=%s", "main" }))):equals("Bump version to 1.2.4")
  t:expect(trim(git(w.origin, { "rev-parse", "v1.2.4^{commit}" }))):equals(w.origin_main())
  t:expect(trim(git(w.origin, { "cat-file", "-t", "v1.2.4" })), "annotated tag"):equals("tag")
  t:expect(trim(git(w.origin, { "tag", "-l", "--format=%(contents:subject)", "v1.2.4" }))):equals("Release v1.2.4")
  -- The commit holds pyproject.toml and nothing else.
  t:expect(trim(git(w.origin, { "show", "--name-only", "--format=", "main" }))):equals("pyproject.toml")
end)

prova.test("the tag is pushed before the branch", opts({ D .. "commit-tag-push" }), function(t)
  local w = world(t)
  -- Origin rejects every branch push: the tag, pushed first, still lands; the branch does not.
  fs.write(w.origin .. "/hooks/pre-receive",
    "#!/bin/sh\nwhile read old new ref; do case \"$ref\" in refs/heads/*) echo rejected; exit 1;; esac; done\nexit 0\n")
  shell.run({ "chmod", "+x", w.origin .. "/hooks/pre-receive" }, { check = true })
  local before = w.origin_main()
  local r = w.run("bump", {})
  t:expect(r.code, "a rejected branch push fails the step"):never():equals(0)
  t:expect(table.concat(w.origin_tags(), " ")):equals("v1.2.4")
  t:expect(w.origin_main()):equals(before)
end)

prova.test("a pyproject-path in another form, at the root, is bumped and committed", opts({ D .. "commit-tag-push" }), function(t)
  local w = world(t)
  local r = w.run("bump", { INPUT_PYPROJECT_PATH = "./pyproject.toml" })
  t:expect(r.code, r.log):equals(0)
  t:expect(w.origin_file("pyproject.toml")):equals(pyproject("1.2.4"))
  t:expect(table.concat(w.origin_tags(), " ")):equals("v1.2.4")
end)

prova.test("inputs shaped like shell code are never run", opts({ D .. "inputs-are-data" }), function(t)
  local w = world(t)
  local marker = w.root .. "/pwned"
  local evil = "x\" ; touch " .. marker .. " ; \"$(touch " .. marker .. ")"
  local r1 = w.run("bump", { INPUT_VERSION_LEVEL = evil })
  t:expect(r1.code):equals(1)
  local r2 = w.run("bump", { INPUT_PYPROJECT_PATH = evil .. "/pyproject.toml" })
  t:expect(r2.code):equals(1)
  t:expect(r2.log):contains("Error: pyproject.toml not found at " .. evil .. "/pyproject.toml")
  t:expect(fs.exists(marker), "an input ran as shell code"):is_false()
  t:expect(#w.origin_tags()):equals(0)

  -- A pyproject.toml that does exist, in a directory whose name is shell code: the action changes
  -- into it as a path, never runs it. (The commit then fails: see "Known gaps" in the design doc.)
  local dir = "x $(touch pwned) `touch pwned`"
  fs.mkdir(w.work .. "/" .. dir)
  fs.write(w.work .. "/" .. dir .. "/pyproject.toml", pyproject("1.2.3"))
  w.run("bump", { INPUT_PYPROJECT_PATH = dir .. "/pyproject.toml" })
  t:expect(fs.exists(w.work .. "/pwned"), "the path ran as shell code"):is_false()
  t:expect(fs.exists(w.work .. "/" .. dir .. "/pwned"), "the path ran as shell code"):is_false()
  t:expect(fs.read(w.work .. "/" .. dir .. "/pyproject.toml"), "uv ran in that directory"):equals(pyproject("1.2.4"))
end)
