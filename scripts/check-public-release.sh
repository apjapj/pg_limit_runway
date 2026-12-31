#!/usr/bin/env bash
# vendored from the internal harness/check-public-release.sh; do not edit here.
# Edit the source there and re-vendor (the internal harness/scripts/vendor-harness.sh).
# vendored-from: the internal harness@0eb22ed
# vendored-sha256: a4d269cbd8c95862c2941977834c3df8c7ec92f55fd8846297f6bdddbae631b2
# check-public-release.sh: fail when something that must never be published is in a release tree or
# a release archive. It runs in lint on every change and in release.sh --prepare on the one-commit
# public tree and on the unpacked PGXN archive, so a problem is found before any tag exists, not by
# the pre-push hook at the public push.
#
#   scripts/check-public-release.sh                 # tracked files of this checkout (lint)
#   scripts/check-public-release.sh --tree DIR      # tracked files of another checkout
#   scripts/check-public-release.sh --archive DIR   # every file under an unpacked archive
#   scripts/check-public-release.sh --require-names --tree DIR   # refuse to run without the name list
#
# The names themselves (hosts, tools, private repositories, the AI assistant, the maintainer's first
# name, the forge account) are read from .forgejo/private-names.txt, or PRIVATE_NAMES. That file
# never ships, so no published file spells them, whole or in fragments. Without it only the generic
# rules run; release.sh passes --require-names, so a release cannot run with the weaker set. Every
# file is scanned with split string fragments joined ('ab'"cd" and "ab" + "cd" read as abcd).
#
# Content rules, every mode:
#   private   any *.lan host name and the private (RFC1918) address ranges
#   names     the listed hosts, tools, private repositories and AI assistant (needs the list)
#   email     any address outside the pgxn.toml maintainer's domain and the RFC 2606 example domains
#   trailer   a co-author trailer
#   person    the maintainer's first name outside the published full name, and the forge account
#             outside a public repository URL (both need the list)
#   search    a function in the default_version install script, or created or altered by an update
#             script to it, whose search_path is not exactly pg_catalog, pg_temp; a SQL-standard
#             body that calls anything without a schema; a committing procedure that does not pin
#             the path in its body (docs/extension-template.md, "Function search_path"); a function
#             created inside a DO block
# Path rules:
#   every mode     the assistant's instruction files or folder
#   --tree         paths in pgxn.toml [archive] leave_out (and the internal CI folder and .mailmap)
#                  are skipped: release.sh leaves them out of the public commit as well as the archive
#   --archive      the internal forge's CI folder and .mailmap, which never ship in the PGXN zip
#   tree, archive  a PostgreSQL 19 pre-release (rc or beta) in a CI matrix: 19.0 is released
#
# No network, no credentials. Exit 0 clean, 1 on any finding, 2 on a usage error.
set -uo pipefail

mode=tree
dir=
require_names=0
if [ "${1:-}" = --require-names ]; then require_names=1; shift; fi
case "${1:-}" in
    "") ;;
    --tree) dir=${2:?--tree needs a directory} ;;
    --archive) mode=archive; dir=${2:?--archive needs a directory} ;;
    -h|--help) sed -n '2,35p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "check-public-release: unknown argument: $1" >&2; exit 2 ;;
esac
if [ -z "$dir" ]; then
    dir=$(cd "$(dirname "$0")/.." && pwd)
fi
cd "$dir" 2>/dev/null || { echo "check-public-release: no such directory: $dir" >&2; exit 2; }

# Generic rules: any *.lan host name, the private address ranges, a co-author trailer and personal
# e-mail addresses. They need no list, so they run everywhere, the public tree included.
lan_re='\b[a-z0-9][a-z0-9.-]*\.lan\b'
rfc_re='(\b192\.168\.|\b10\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\b|\b172\.(1[6-9]|2[0-9]|3[01])\.)'
private_re="($lan_re|$rfc_re)"
coauthor_re='co-authored-by[:]'
email_re='[A-Za-z0-9._%+-]+@([A-Za-z0-9-]+\.)+[A-Za-z]{2,}'

# Named rules: the build hosts, internal tools and repositories, the AI assistant, the maintainer's
# first name and the forge account. The names are in no file that ships: they come from the internal
# list (.forgejo/private-names.txt, which release.sh always leaves out; PRIVATE_NAMES overrides).
# A public tree has no list, so lint there runs the generic rules only and says so. release.sh
# passes --require-names, so a release never runs with the weaker set.
names_file=${PRIVATE_NAMES:-$PWD/.forgejo/private-names.txt}
names_re=""; ai_words=(); first_name=""; family_name=""; account=""
if [ -f "$names_file" ]; then
    while read -r kind pat rest; do
        case "$kind" in ''|'#'*) continue ;; esac
        case "$kind" in
            host|tool|repo) names_re="${names_re:+$names_re|}$pat" ;;
            ai) names_re="${names_re:+$names_re|}$pat"; ai_words+=("$pat") ;;
            person) first_name=$pat; family_name=${rest%% *} ;;
            account) account=$pat ;;
            path) ;;
            *) echo "check-public-release: unknown kind '$kind' in $names_file" >&2; exit 2 ;;
        esac
    done < "$names_file"
    [ -n "$names_re" ] || { echo "check-public-release: $names_file lists no names" >&2; exit 2; }
    names_re="\b($names_re)\b"
elif [ "$require_names" = 1 ]; then
    echo "check-public-release: --require-names: no private name list at $names_file" >&2
    exit 2
fi

# A name split into string fragments ('ab'"cd", "ab" + "cd") is joined before the scan, so the
# trick that hid names from earlier checks cannot hide them now.
joined() { sed -E "s/['\"][[:space:]]*(\+|\|\|)?[[:space:]]*['\"]//g" "$1"; }

maint_domain=
if [ -f pgxn.toml ]; then
    maint_domain=$(sed -n 's/^maintainer *= *"[^<]*<[^@>]*@\([^>]*\)>".*/\1/p' pgxn.toml | head -1)
fi

if [ "$mode" = tree ]; then
    git rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "check-public-release: $dir is not a git checkout; use --archive" >&2; exit 2; }
    # What release.sh leaves out of the public commit is not checked here: the internal CI folder,
    # .mailmap and pgxn.toml [archive] leave_out. The same list is read by pgxn-meta.py.
    mapfile -t files < <(git ls-files | python3 -c '
import fnmatch, sys, tomllib
# The same fixed list as pgxn-meta.py ALWAYS_LEAVE_OUT; the template test checks the two agree.
# The internal-only template paths come from the "path" entries of the private name list.
rules = [".forgejo/", ".mailmap"]
if len(sys.argv) > 1 and sys.argv[1]:
    rules += [l.split()[1] for l in open(sys.argv[1]) if l.split()[:1] == ["path"]]
try:
    rules += list((tomllib.load(open("pgxn.toml", "rb")).get("archive") or {}).get("leave_out") or [])
except FileNotFoundError:
    pass
for line in sys.stdin:
    rel = line.rstrip("\n")
    if not any(rel == r.rstrip("/") or (r.endswith("/") and rel.startswith(r))
               or ("*" in r and fnmatch.fnmatchcase(rel, r)) for r in rules):
        print(rel)
' "$([ -f "$names_file" ] && printf '%s' "$names_file")")
else
    mapfile -t files < <(find . -type f -printf '%P\n' | sort)
fi

findings=0
report() { printf '  FAIL  %s\n' "$1"; findings=$((findings + 1)); }

for f in "${files[@]}"; do
    [ -f "$f" ] || continue
    base=${f##*/}
    for w in "${ai_words[@]}"; do
        case "/${f,,}" in
            */."$w"/*|*/"$w".md|*/"$w".local.md)
                report "$f: an assistant instruction file is in the release" ;;
        esac
    done
    if [ "$mode" = archive ]; then
        case "$f" in
            .forgejo/*) report "$f: the internal CI folder must not ship in the archive" ;;
        esac
        [ "$base" = .mailmap ] && report "$f: .mailmap must not ship in the archive"
    fi
    # The gitleaks config lists private ranges as secret keywords on purpose.
    [ "$base" = .gitleaks.toml ] && continue
    grep -Iq . "$f" 2>/dev/null || continue   # binary or empty

    while IFS= read -r hit; do
        report "$f:${hit%%:*}: private host or address"
    done < <(joined "$f" | grep -niE "$private_re" 2>/dev/null | cut -c1-200)

    while IFS= read -r hit; do
        report "$f:${hit%%:*}: co-author trailer"
    done < <(grep -niE "$coauthor_re" "$f" 2>/dev/null | cut -c1-200)

    while IFS= read -r line; do
        n=${line%%:*}
        for addr in $(printf '%s\n' "${line#*:}" | grep -oE "$email_re"); do
            domain=${addr#*@}; domain=${domain,,}
            case "$domain" in
                example.com|example.org|example.net|*.example.com|*.example.org|*.example.net) continue ;;
                *.example|*.invalid|*.test|*.localhost) continue ;;
            esac
            [ -n "$maint_domain" ] && [ "$domain" = "${maint_domain,,}" ] && continue
            report "$f:$n: email address $addr is outside the maintainer domain${maint_domain:+ ($maint_domain)}"
        done
    done < <(grep -nE "$email_re" "$f" 2>/dev/null)
done

# Every function in the extension's install script (the control file's default_version) must pin
# search_path to pg_catalog, pg_temp, or have a SQL-standard body (BEGIN ATOMIC / RETURN), whose
# names were resolved at CREATE time. Otherwise a function, operator, type or view created in a
# schema other roles can write to (public before PostgreSQL 15) can run in place of the catalog one
# with the caller's rights. C and internal functions are not checked. Update scripts to the
# default_version are scanned for what they create or alter. A SQL-standard body must
# schema-qualify every call, operator and cast type (keyword types excepted), and avoid LIKE,
# BETWEEN, NULLIF and the other constructs that look an operator up by name; so must views, column
# defaults, CHECK constraints, generated columns and index expressions, which are stored the same way; a procedure that commits pins the path in its body first and after every
# COMMIT or ROLLBACK, and names nothing without a schema before that. A path must list pg_temp, last.
# The catalog half is in the template's test/00_install.sql; the rule is in
# docs/extension-template.md.
while IFS= read -r hit; do
    report "$hit"
done < <(python3 - <<'PY'
import glob, os, re

SAFE_VALUE = r"\"?pg_catalog\"?\s*,\s*\"?pg_temp\"?"
SAFE = r"(?:'" + SAFE_VALUE + r"'|" + SAFE_VALUE + r")"
PIN = (r"PERFORM\s+pg_catalog\.set_config\(\s*'search_path'\s*,\s*'pg_catalog,\s*pg_temp'\s*,"
       r"\s*true\s*\)\s*;")
KEYWORDS = set("""
select from where and or not in exists values case when then else end coalesce nullif greatest least
cast array row any all some on using over filter within as join lateral extract position substring
trim overlay if elsif while return perform raise loop for foreach into begin atomic declare execute
grouping table is distinct like ilike similar between with recursive union intersect except numeric
decimal varchar char character varying bit timestamp time interval float double precision order by
group having limit offset returning set default check primary key unique nulls collate rows range
partition insert update delete do nothing conflict call commit rollback get diagnostics stacked
assert continue exit new old found query strict concurrently only window operator
""".split())
# Variable types a DECLARE section may name without a schema, because no caller can shadow them:
# %TYPE of a variable, %TYPE / %ROWTYPE of a schema-qualified relation, a schema-qualified type
# (pg_catalog.record and pg_catalog.refcursor too: bare record and refcursor took planted pg_temp
# types, and a bare table%ROWTYPE took a temporary table, in the same test), and the SQL keyword types,
# which the grammar maps straight to pg_catalog (measured on PostgreSQL 14 and 19 with planted types of
# the same names in pg_temp and in a schema ahead of pg_catalog). Other names (text, timestamptz,
# int8, bool, regclass, json, jsonb, tid ...) are ordinary names that a planted type can take.
KEYWORD_TYPE = (r"(bigint|integer|int|smallint|boolean|real|double\s+precision|float|numeric|decimal|dec"
                r"|char|character|character\s+varying|varchar|interval|bit|bit\s+varying"
                r"|timestamp(\s+with(out)?\s+time\s+zone)?|time(\s+with(out)?\s+time\s+zone)?)"
                r"(\s*\(\s*\d+(\s*,\s*\d+)?\s*\))?(\s*\[\s*\d*\s*\])*")
DECL_TYPES_OK = re.compile(r"(?i)^([\w@\"]+%type|[\w@\"]+\.[\w\"]+%rowtype|[\w@\"]+\.[\w\"]+\.[\w\"]+%type"
                           r"|[\w\"@]+\.[\w\"]+(?!.*%).*|"
                           + KEYWORD_TYPE + r")$")
ALIASES = {"int": "integer", "int4": "integer", "int8": "bigint", "int2": "smallint",
           "bool": "boolean", "varchar": "character varying", "float8": "double precision",
           "float4": "real", "timestamptz": "timestamp with time zone", "decimal": "numeric"}
MULTI = ("double", "character", "timestamp", "time", "bit", "interval")


def lex(text, keep_search_path_values=True):
    """One pass over SQL: comments become spaces, string and dollar-quoted literals become spaces and
    are returned as (start, end, body) so their text can be examined. Line breaks are kept, so
    positions and line numbers stay valid. A literal right after search_path = / TO is kept."""
    out, lits, i, n = list(text), [], 0, len(text)

    def blank(a, b):
        for k in range(a, b):
            if out[k] != "\n":
                out[k] = " "
    while i < n:
        c = text[i]
        if text.startswith("--", i):
            j = text.find("\n", i); j = n if j < 0 else j
            blank(i, j); i = j
        elif text.startswith("/*", i):
            depth, j = 1, i + 2
            while j < n and depth:
                if text.startswith("/*", j):
                    depth += 1; j += 2
                elif text.startswith("*/", j):
                    depth -= 1; j += 2
                else:
                    j += 1
            blank(i, j); i = j
        elif c == "'":
            esc = i > 0 and text[i - 1] in "eE" and (i < 2 or not (text[i - 2].isalnum() or text[i - 2] == "_"))
            j = i + 1
            while j < n:
                if esc and text[j] == "\\":
                    j += 2; continue
                if text[j] == "'":
                    if j + 1 < n and text[j + 1] == "'":
                        j += 2; continue
                    break
                j += 1
            j = min(j + 1, n)
            before = "".join(out[max(0, i - 40):i])
            if not (keep_search_path_values and re.search(r"(?i)search_path\s*(=|TO)\s*$", before)):
                lits.append((i, j, text[i + 1:j - 1].replace("''", "'")))
                blank(i, j)
            i = j
        elif c == '"':
            j = text.find('"', i + 1); j = n if j < 0 else j + 1
            i = j
        elif c == "$":
            m = re.match(r"\$([A-Za-z_][A-Za-z_0-9]*)?\$", text[i:])
            if m and not (i > 0 and (text[i - 1].isalnum() or text[i - 1] == "_")):
                tag = m.group(0)
                j = text.find(tag, i + len(tag))
                j = n if j < 0 else j + len(tag)
                lits.append((i, j, text[i + len(tag):j - len(tag)] if j < n or text.endswith(tag) else text[i + len(tag):]))
                blank(i, j); i = j
            else:
                i += 1
        else:
            i += 1
    return "".join(out), lits


def split_top(s):
    out, depth, cur = [], 0, ""
    for ch in s:
        depth += {"(": 1, ")": -1}.get(ch, 0)
        if ch == "," and depth == 0:
            out.append(cur); cur = ""
        else:
            cur += ch
    if cur.strip():
        out.append(cur)
    return out


def norm_type(arg):
    a = re.split(r"(?i)\s+default\s+|\s*=\s*", arg.strip())[0].strip().lower()
    toks = a.split()
    if not toks or toks[0] == "out":
        return None
    if toks[0] in ("in", "inout", "variadic"):
        toks = toks[1:]
    if len(toks) >= 2 and toks[0] not in MULTI:
        toks = toks[1:]
    t = " ".join(toks).replace('"', "")
    t = re.sub(r"^pg_catalog\.", "", t)
    t = re.sub(r"\(.*\)", "", t).strip()
    return ALIASES.get(t, t)


def sig_of(name, args):
    n = re.sub(r"^(@extschema@|[a-z_][a-z0-9_]*)\.", "", name.replace('"', "").lower())
    if args is None:
        return (n, None)
    return (n, tuple(t for t in (norm_type(a) for a in split_top(args)) if t))


# Catalog functions that take no argument. A call to one with empty parentheses cannot bind a plant
# while the path is the one CREATE / ALTER EXTENSION sets (the extension's schema, then the schemas
# of required extensions): pg_catalog is searched first whenever a path does not name it, pg_temp is
# never searched for functions, a call with no argument has no implicit cast through which a plant
# could be a better match, and a plant with only defaulted parameters expands to the same empty list,
# so the earlier schema, pg_catalog, wins. Measured on PostgreSQL 14 and 19 with search_path =
# public: for each name below, public.name(), public.name(integer DEFAULT 1) and
# public.name(text DEFAULT 'a') planted; column defaults and a view calling each one as name()
# bound nothing in public, while a control column DEFAULT now(5) bound public.now(integer).
# The exception needs a script that never sets search_path at top level, and the call must be
# exactly name().
ZERO_ARG_CATALOG = {"now", "clock_timestamp", "statement_timestamp", "transaction_timestamp",
                    "timeofday", "random", "gen_random_uuid", "pg_backend_pid", "current_database",
                    "txid_current", "pg_current_xact_id"}


def unqualified_calls(code, zero_arg_ok=False):
    """Names called without a schema in code that is already free of comments and literals. With
    zero_arg_ok, name() for a ZERO_ARG_CATALOG name is not counted (the caller checks the path)."""
    found = set()
    for m in re.finditer(r"(?<![\w.$\"])([A-Za-z_][A-Za-z_0-9]*)\s*\((\s*\))?", code):
        if m.group(1).lower() in KEYWORDS:
            continue
        if zero_arg_ok and m.group(2) is not None and m.group(1).lower() in ZERO_ARG_CATALOG:
            continue
        found.add(m.group(1))
    return sorted(found)


OP_CHARS = r"[+\-*/<>=~!@#%^&|`?]"
# Constructs that look up an operator by name on the path: LIKE (~~), ILIKE, SIMILAR TO, BETWEEN
# (>= and <=), IS DISTINCT FROM, NULLIF, a simple CASE (=) and IN (subquery). Measured on PostgreSQL
# 14 and 19: each bound a planted better-matching operator in a SQL-standard body. IN (list) coerces
# to a common type first and bound the catalog operator, so it is not listed. ANY/ALL/SOME take the
# operator written before them, which the operator rule below already sees.
NAMED_OPS = re.compile(r"(?is)\b(NOT\s+)?(I?LIKE|SIMILAR\s+TO|BETWEEN|IS\s+(NOT\s+)?DISTINCT\s+FROM|NULLIF\s*\("
                       r"|IN\s*\(\s*SELECT\b)")


def bare_operators_and_types(code):
    """Operators and types a SQL-standard body names without a schema. Its operators and types are
    bound when it is created, under the installer's path, so a planted better match stays bound.
    OPERATOR(pg_catalog.x) and pg_catalog.type pass; so do the SQL keyword types."""
    found = set()
    code = re.sub(r"@extschema(:[\w]+)?@", "extschema", code)
    code = re.sub(r"(?is)\bOPERATOR\s*\(\s*[\w\"]+\s*\.\s*" + OP_CHARS + r"+\s*\)", " ", code)
    # Casts: ::type and CAST(x AS type) must name a schema or a keyword type.
    tyname = r"([\w\"]+(?:\s*\.\s*[\w\"]+)?(?:\s+(?:precision|varying|with(?:out)?\s+time\s+zone))?)"
    for m in re.finditer(r"(?is)(?:::\s*|\bCAST\s*\((?:[^()]|\([^()]*\))*?\bAS\s+)" + tyname, code):
        ty = m.group(1)
        if "." not in ty and not re.fullmatch(KEYWORD_TYPE, ty, re.I):
            found.add(f"type {ty}")
    for m in NAMED_OPS.finditer(code):
        name = re.sub(r"\s+", " ", m.group(2).upper())
        found.add("IN (subquery)" if name.startswith("IN") else name.rstrip("( "))
    if re.search(r"(?is)\bCASE\s+(?!WHEN\b)\S", code):
        found.add("simple CASE (=)")
    stripped = re.sub(r"::", "  ", code)
    for m in re.finditer(OP_CHARS + "+", stripped):
        op = m.group(0)
        before = stripped[:m.start()].rstrip()
        after = stripped[m.end():].lstrip()
        if op == "*" and (re.search(r"(?i)(\bselect|,|\(|\.)$", before) or after.startswith(")")):
            continue          # SELECT *, t.*, count(*)
        if op == "=>" :
            continue          # named argument
        if op == "-" and re.match(r"\d", after) and (not before or re.search(r"[(,=<>+*/]$|\b(select|return|then|else|when|and|or|not)$", before, re.I)):
            continue          # a negative literal is folded by the parser
        found.add(f"operator {op}")
    return sorted(found)


def check_committing_procedure(body, defaults):
    """A procedure that commits cannot have a SET clause. It passes when it pins the path itself:
    its first statement is the pin, every COMMIT or ROLLBACK is followed by the pin, and nothing runs
    before the first pin with an unqualified name (DECLARE initialisers, variable types, parameter
    defaults). Returns None when it passes, else the reason."""
    plain, lits = lex(body, keep_search_path_values=False)
    if not re.search(r"(?i)\b(COMMIT|ROLLBACK)\b", plain):
        return "it does not pin search_path to pg_catalog, pg_temp and has no SQL-standard body"
    # Literals are blanked; put back the two the pin needs, so the pin can be matched exactly.
    chars = list(plain)
    for a, b, text in lits:
        if text in ("search_path", "pg_catalog, pg_temp") and body[a] == "'":
            chars[a:b] = list("'" + text + "'") + [" "] * (b - a - len(text) - 2)
    withpin = "".join(chars)
    m = re.search(r"(?is)^\s*(?:DECLARE\b(.*?))?\bBEGIN\b", withpin)
    if not m:
        return "it commits, so it cannot carry a SET clause, and its body could not be read"
    declare = m.group(1) or ""
    rest = withpin[m.end():]
    if not re.match(r"(?is)\s*" + PIN, rest):
        return ("it commits, so its first statement must be "
                "PERFORM pg_catalog.set_config('search_path', 'pg_catalog, pg_temp', true);")
    for tc in re.finditer(r"(?is)\b(COMMIT|ROLLBACK)(\s+AND\s+(NO\s+)?CHAIN)?\s*;", rest):
        if not re.match(r"(?is)\s*" + PIN, rest[tc.end():]):
            return f"a {tc.group(1).upper()} is not followed by the search_path pin"
    bad = unqualified_calls(declare) + unqualified_calls(defaults)
    for decl in re.split(r";", declare):
        d = re.sub(r"(?is)(:=|=|\bDEFAULT\b).*$", "", decl).strip()
        d = re.sub(r"(?i)\b(CONSTANT|NOT\s+NULL)\b", "", d).strip()
        toks = d.split(None, 1)
        if len(toks) == 2 and not re.match(r"(?i)^(alias\s+for|cursor\b)", toks[1]):
            if not DECL_TYPES_OK.match(toks[1].strip()):
                bad.append(f"type {toks[1].strip()}")
    if bad:
        return ("it commits, and before its first pin it names "
                + ", ".join(sorted(set(bad))) + " without a schema")
    return None


def scan(script, report_all):
    raw = open(script).read()
    findings = []
    line_of = lambda pos: raw.count("\n", 0, pos) + 1
    src, lits = lex(raw)
    for a, b, text in lits:
        if raw[a] == "$" and re.search(r"(?i)\bDO\s*$", src[max(0, a - 10):a]):
            if re.search(r"(?i)\bCREATE\s+(OR\s+REPLACE\s+)?(FUNCTION|PROCEDURE)\b", text):
                findings.append(f"{script}:{line_of(a)}: a DO block creates a function; create it at top level so its search_path can be checked")

    def body_in(a, b):
        # The body is the literal right after AS, not any literal in the statement: a quoted
        # parameter default (DEFAULT '1s') comes first, and a long one must not stand in for it.
        for (s, e, t) in lits:
            if a <= s < b and re.search(r"(?i)\bAS\s*$", src[a:s]):
                return t
        return None
    # A script whose first statement (after the \echo guard) is SET [LOCAL] search_path = pg_catalog,
    # pg_temp, and which never sets search_path again at top level, creates everything it binds at
    # creation (stored expressions, SQL-standard bodies) under that path: a plant in the extension's
    # schema or public cannot be seen. CREATE/ALTER EXTENSION restore the caller's path afterwards.
    head = re.sub(r"(?m)^[ \t]*\\.*$", " ", src)
    first = re.match(r"(?is)\s*SET\s+(?:LOCAL\s+|SESSION\s+)?search_path\s*(?:=|TO)\s*" + SAFE + r"\s*;", head)
    script_pinned = first is not None
    # A script that never sets search_path at top level runs under the path CREATE / ALTER EXTENSION
    # set, which searches pg_catalog first (ZERO_ARG_CATALOG). A function's own SET clause does not count.
    path_untouched = re.search(r"(?is)(?:^|;)\s*(?:SET\s+(?:LOCAL\s+|SESSION\s+)?search_path\b|RESET\s+(?:search_path|ALL)\b)", head) is None \
        and not any(t2.strip().lower() == "search_path" and re.search(r"(?i)set_config\s*\(\s*$", src[max(0, a2 - 40):a2])
                    for a2, b2, t2 in lits)
    if script_pinned:
        later = head[first.end():]
        off = first.end()
        if re.search(r"(?is)(?:^|;)\s*(?:SET\s+(?:LOCAL\s+|SESSION\s+)?search_path\b|RESET\s+(?:search_path|ALL)\b)", later):
            script_pinned = False
        for a2, b2, t2 in lits:
            if a2 >= off and t2.strip().lower() == "search_path" and re.search(r"(?i)set_config\s*\(\s*$", src[max(0, a2 - 40):a2]):
                script_pinned = False
    ends = [mt.start() for mt in re.finditer(
        r"(?im)^\s*(?:CREATE|ALTER|REVOKE|GRANT|COMMENT|DO|SELECT|INSERT|UPDATE|DELETE|DROP)\b", src)]
    state, touched, events = {}, set(), []
    for mt in re.finditer(r"(?im)^\s*CREATE\s+(?:OR\s+REPLACE\s+)?(FUNCTION|PROCEDURE)\s+([\w@.\"]+)\s*\(", src):
        events.append(("create", mt))
    for mt in re.finditer(r"(?is)\bALTER\s+(FUNCTION|PROCEDURE)\s+([\w@.\"]+)\s*(\()?", src):
        events.append(("alter", mt))
    events.sort(key=lambda e: e[1].start())
    for kind, mt in events:
        nxt = [e for e in ends if e > mt.end()]
        stop = nxt[0] if nxt else len(src)
        args, rest = None, src[mt.end():stop]
        if mt.group(0).rstrip().endswith("("):
            depth, i = 1, 0
            while i < len(rest) and depth:
                depth += {"(": 1, ")": -1}.get(rest[i], 0); i += 1
            args, rest = rest[:i - 1], rest[i:]
        stmt = src[mt.start():stop]
        if kind == "create" and re.search(r"(?i)\bBEGIN\s+ATOMIC\b", stmt):
            # A SQL-standard body holds statements of its own; it ends at its END.
            ba = re.search(r"(?i)\bBEGIN\s+ATOMIC\b", src[mt.start():]).end() + mt.start()
            em = re.search(r"(?i)\bEND\s*;", src[ba:])
            stop = ba + em.end() if em else len(src)
            stmt = src[mt.start():stop]
        sig = sig_of(mt.group(2), args)
        line = line_of(mt.start(2))
        if kind == "create":
            touched.add(sig)
            defaults = " ".join(re.findall(r"(?is)(?:\bDEFAULT\b|=)([^,]*)", args or ""))
            setm = re.search(r"(?is)\bSET\s+search_path\s*(?:=|TO)\s*(.*?)\s*(?=\n|\bAS\b|\bLANGUAGE\b|\bSET\b|\bSECURITY\b|\bSTABLE\b|\bIMMUTABLE\b|\bVOLATILE\b|$)", stmt)
            if re.search(r"(?i)\bBEGIN\s+ATOMIC\b", stmt) or (
                    re.search(r"(?i)\bRETURN\s", stmt) and body_in(mt.start(), stop) is None):
                atomic = stmt[re.search(r"(?i)\bBEGIN\s+ATOMIC\b|\bRETURN\s", stmt).start():]
                calls = unqualified_calls(atomic, path_untouched) + unqualified_calls(defaults, path_untouched)
                ops = bare_operators_and_types(atomic)
                if script_pinned:
                    calls, ops = [], []
                why = []
                if calls:
                    why.append(f"its SQL-standard body calls {', '.join(calls)} without a schema")
                if ops:
                    why.append(f"its SQL-standard body binds {', '.join(ops)} at creation under the "
                               "installer's path; use OPERATOR(pg_catalog.x) and pg_catalog types")
                state[sig] = (not why, line, "; ".join(why))
            elif re.search(r"(?i)\bLANGUAGE\s+'?(c|internal)'?\b", stmt):
                state[sig] = (True, line, "")
            elif setm:
                ok = re.fullmatch(SAFE, setm.group(1).strip()) is not None
                state[sig] = (ok, line, "" if ok else
                              f"its search_path {setm.group(1).strip()} is not exactly pg_catalog, pg_temp (pg_temp must be listed, last)")
            elif mt.group(1).upper() == "PROCEDURE" and body_in(mt.start(), stop) is not None:
                why = check_committing_procedure(body_in(mt.start(), stop), defaults)
                state[sig] = (why is None, line, why or "")
            else:
                state[sig] = (False, line, "it does not pin search_path to pg_catalog, pg_temp and has no SQL-standard body")
        else:
            targets = [s for s in state if s[0] == sig[0] and (sig[1] is None or s[1] == sig[1])] or [sig]
            if re.match(r"(?is)\s*SET\s+search_path\s*(=|TO)\s*" + SAFE + r"\s*;", rest):
                new = (True, line, "")
            elif re.match(r"(?is)\s*(RESET\s+(search_path|ALL)|SET\s+search_path\b)", rest):
                new = (False, line, "a later ALTER resets its search_path or sets one that is not exactly pg_catalog, pg_temp")
            else:
                continue
            for s in targets:
                old = state.get(s)
                if old and old[2].startswith("its SQL-standard body"):
                    continue
                state[s] = new
                touched.add(s)
    for s, (ok, line, why) in sorted(state.items(), key=lambda kv: kv[1][1]):
        if not ok and (report_all or s in touched):
            findings.append(f"{script}:{line}: function {s[0]}: {why}")
    if not script_pinned:
        findings += stored_expressions(script, src, line_of, path_untouched)
    return findings


def balanced(src, i):
    """src[i] is "("; return the index just past its matching ")"."""
    depth = 0
    for j in range(i, len(src)):
        depth += {"(": 1, ")": -1}.get(src[j], 0)
        if depth == 0:
            return j + 1
    return len(src)


def statement_end(src, i):
    j = src.find(";", i)
    return len(src) if j < 0 else j


def default_expr(src, i):
    """The expression after DEFAULT at i: up to a top-level comma, a closing parenthesis, the end of
    the statement or the next column constraint."""
    depth, j = 0, i
    while j < len(src):
        c = src[j]
        if c == "(":
            depth += 1
        elif c == ")":
            if depth == 0:
                break
            depth -= 1
        elif c in ",;" and depth == 0:
            break
        elif depth == 0 and re.match(r"(?i)\b(NOT\s+NULL|NULL|CHECK|CONSTRAINT|REFERENCES|PRIMARY|UNIQUE|"
                                     r"GENERATED|COLLATE)\b", src[j:]) and not re.match(r"\w", src[j - 1]):
            break
        j += 1
    return src[i:j]


def stored_expressions(script, src, line_of, zero_arg_ok=False):
    """Views, column defaults, CHECK constraints, generated columns and index expressions are stored
    as parse trees, like a SQL-standard body: their functions and operators are bound when they are
    created, under the installer's path, and a planted better match stays bound. A superuser who
    reads the view or inserts the row then runs the planted code. Every call must name its schema
    and every operator must be written OPERATOR(pg_catalog.x)."""
    exprs = []      # (position, what, expression)
    for m in re.finditer(r"(?im)^\s*CREATE\s+(?:OR\s+REPLACE\s+)?(?:TEMP(?:ORARY)?\s+)?(?:RECURSIVE\s+)?"
                         r"(MATERIALIZED\s+)?VIEW\s+(?:IF\s+NOT\s+EXISTS\s+)?([\w@.\"]+)", src):
        end = statement_end(src, m.end())
        j, body = m.end(), None
        while j < end:
            if src[j] == "(":
                j = balanced(src, j); continue
            am = re.match(r"(?i)AS\b", src[j:])
            if am and not re.match(r"\w", src[j - 1]):
                body = src[j + 2:end]; break
            j += 1
        if body is not None:
            exprs.append((m.start(2), f"view {m.group(2)}", re.sub(r"(?i)\bWITH\s+(CASCADED\s+|LOCAL\s+)?CHECK\s+OPTION\s*$", "", body.strip())))
    for m in re.finditer(r"(?im)^\s*(?:CREATE|ALTER)\s+(?:UNLOGGED\s+)?(TABLE|DOMAIN)\s+(?:IF\s+(?:NOT\s+)?EXISTS\s+)?(?:ONLY\s+)?([\w@.\"]+)", src):
        end = statement_end(src, m.end())
        stmt_from = m.end()
        for d in re.finditer(r"(?i)\bDEFAULT\b", src[stmt_from:end]):
            e = default_expr(src, stmt_from + d.end())
            if e.strip():
                exprs.append((m.start(2), f"{m.group(1).lower()} {m.group(2)} default", e))
        for c in re.finditer(r"(?i)\b(CHECK|GENERATED\s+ALWAYS\s+AS)\s*\(", src[stmt_from:end]):
            k = stmt_from + c.end() - 1
            what = "check constraint" if c.group(1).upper() == "CHECK" else "generated column"
            exprs.append((m.start(2), f"{m.group(1).lower()} {m.group(2)} {what}", src[k + 1:balanced(src, k) - 1]))
    for m in re.finditer(r"(?im)^\s*CREATE\s+(?:UNIQUE\s+)?INDEX\b[^;]*?\bON\s+(?:ONLY\s+)?([\w@.\"]+)\s*(?:USING\s+\w+\s*)?\(", src):
        k = m.end() - 1
        close = balanced(src, k)
        cols = src[k + 1:close - 1]
        exprs.append((m.start(1), f"index on {m.group(1)}", cols))
        end = statement_end(src, close)
        w = re.search(r"(?i)\bWHERE\b", src[close:end])
        if w:
            exprs.append((m.start(1), f"index on {m.group(1)} predicate", src[close + w.end():end]))
    out = []
    for pos, what, e in sorted(exprs, key=lambda x: x[0]):
        calls = unqualified_calls(e, zero_arg_ok)
        ops = bare_operators_and_types(e)
        why = []
        if calls:
            why.append(f"calls {', '.join(calls)} without a schema")
        if ops:
            why.append(f"binds {', '.join(ops)}")
        if why:
            out.append(f"{script}:{line_of(pos)}: {what}: " + "; ".join(why)
                       + " at creation under the installer's path; use pg_catalog.f() and OPERATOR(pg_catalog.x)")
    return out


for control in sorted(glob.glob("*.control") + glob.glob("*/*.control")):
    m = re.search(r"^\s*default_version\s*=\s*'([^']+)'", open(control).read(), re.M)
    if not m:
        continue
    ext = os.path.basename(control)[:-len(".control")]
    d = os.path.dirname(control)
    full = os.path.join(d, f"{ext}--{m.group(1)}.sql")
    if os.path.isfile(full):
        for f in scan(full, True):
            print(f)
    for upd in sorted(glob.glob(os.path.join(d, f"{ext}--*--{m.group(1)}.sql"))):
        for f in scan(upd, False):
            print(f)
PY
)

# One pass over every file in Python for the rules a line-by-line grep cannot do well:
#   names     listed names with a letter-only boundary on the right (NAME_ci and NAME2 are hits),
#             after joining string fragments, also across lines ('a' 'b', 'a' + 'b', 'a' || 'b',
#             backslash-newline), after NFKC folding, and inside base64 and hex runs
#   paths     the same names in file and folder names
#   binary    any binary file (a NUL byte or not UTF-8; UTF-16 counts) unless pgxn.toml
#             [archive] allow_binary lists it (globs): a text scan cannot see inside one
#   unicode   zero-width characters, and words that mix Latin with Cyrillic or Greek letters
# The binary and unicode rules need no list; the others do.
read -r -d '' scan_py <<'PY'
import base64, binascii, fnmatch, os, re, sys, tomllib, unicodedata
names_file, files = sys.argv[1], [f for f in sys.stdin.read().split("\0") if f]
words, first, family, account = [], None, None, None
if names_file:
    for line in open(names_file, encoding="utf-8"):
        p = line.split()
        if not p or p[0].startswith("#"):
            continue
        if p[0] in ("host", "tool", "repo", "ai"):
            words.append(p[1])
        elif p[0] == "person":
            first, family = p[1], (p[2] if len(p) > 2 else "")
        elif p[0] == "account":
            account = p[1]
L, R = r"(?<![a-z0-9])", r"(?![a-z])"
names = re.compile(L + "(?:" + "|".join(words) + ")" + R, re.I) if words else None
# Inside decoded bytes the name may run into anything, so no boundaries there.
bare = re.compile("|".join(words), re.I) if words else None
first_re = re.compile(L + re.escape(first) + R + "(?![ \t]+" + re.escape(family) + ")", re.I) if first else None
account_re = re.compile(r"(?<!github\.com/)" + L + re.escape(account) + R, re.I) if account else None
try:
    allow = (tomllib.load(open("pgxn.toml", "rb")).get("archive") or {}).get("allow_binary") or []
except (FileNotFoundError, tomllib.TOMLDecodeError):
    allow = []
JOIN = re.compile(r"""\\\r?\n|['"][ \t]*(?:(?:\+|\|\|)[ \t]*)?(?:\\?\r?\n[ \t]*(?:(?:\+|\|\|)[ \t]*)?)*['"]""")
ZERO = re.compile("[\u200b\u200c\u200d\u2060\u00ad\ufeff]")
B64 = re.compile(r"[A-Za-z0-9+/]{6,}={0,2}")
HEX = re.compile(r"(?:\\x[0-9a-fA-F]{2}){4,}|(?<![0-9a-fA-F])(?:[0-9a-fA-F]{2}){5,}(?![0-9a-fA-F])")
out = []
def report(f, n, what):
    out.append(f"{f}:{n}: {what}")
def joined(t):
    parts, pos, last = [], [], 0
    for m in JOIN.finditer(t):
        parts.append(t[last:m.start()]); pos.extend(range(last, m.start())); last = m.end()
    parts.append(t[last:]); pos.extend(range(last, len(t)))
    return "".join(parts), pos
def decoded(t):
    for m in B64.finditer(t):
        s = m.group(0)
        try:
            yield m.start(), base64.b64decode(s + "=" * (-len(s) % 4)).decode("utf-8")
        except (binascii.Error, UnicodeDecodeError, ValueError):
            pass
    for m in HEX.finditer(t):
        try:
            yield m.start(), bytes.fromhex(m.group(0).replace("\\x", "")).decode("utf-8")
        except (ValueError, UnicodeDecodeError):
            pass
def script_of(ch):
    n = unicodedata.name(ch, "")
    return "latin" if "LATIN" in n else "cyrillic" if "CYRILLIC" in n else "greek" if "GREEK" in n else None
for f in files:
    if names and names.search(unicodedata.normalize("NFKC", f)):
        report(f, 0, "a file or folder name is a build or test host, internal tool, private repository or AI assistant name")
    if not os.path.isfile(f):
        continue
    raw = open(f, "rb").read()
    try:
        if b"\0" in raw:
            raise UnicodeDecodeError("utf-8", b"", 0, 1, "NUL")
        t = raw.decode("utf-8")
    except UnicodeDecodeError:
        if not any(fnmatch.fnmatchcase(f, g) for g in allow):
            report(f, 0, "binary file not listed in pgxn.toml [archive] allow_binary")
        continue
    if os.path.basename(f) == ".gitleaks.toml":
        continue
    line = lambda i: t.count("\n", 0, i) + 1
    for m in ZERO.finditer(t):
        if not (m.group(0) == "\ufeff" and m.start() == 0):
            report(f, line(m.start()), f"invisible character U+{ord(m.group(0)):04X}")
    for m in re.finditer(r"\w+", t):
        if len({script_of(c) for c in m.group(0)} - {None}) > 1:
            report(f, line(m.start()), "a word mixes Latin with Cyrillic or Greek letters")
    if not names:
        continue
    j, pos = joined(unicodedata.normalize("NFKC", t)) if unicodedata.is_normalized("NFKC", t) else joined(t)
    seen = set()
    for rx, what in ((names, "build or test host, internal tool, private repository or AI assistant name"),
                     (first_re, "maintainer's first name outside the published maintainer name"),
                     (account_re, "forge account name outside a public repository URL")):
        if rx is None:
            continue
        for m in rx.finditer(j):
            n = line(pos[m.start()]) if m.start() < len(pos) else line(len(t))
            if (n, what) not in seen:
                seen.add((n, what)); report(f, n, what)
    if not unicodedata.is_normalized("NFKC", t):
        for m in names.finditer(unicodedata.normalize("NFKC", t)):
            report(f, 0, "a listed name in compatibility characters (NFKC)"); break
    for at, d in decoded(t):
        if bare.search(d):
            report(f, line(at), "a listed name inside a base64 or hex run")
print("\n".join(out))
PY
while IFS= read -r hit; do
    [ -n "$hit" ] && report "$hit"
done < <(printf '%s\0' "${files[@]}" | python3 -c "$scan_py" "$([ -n "$names_re" ] && printf '%s' "$names_file")")

# A required check named after a PostgreSQL 19 pre-release never reports once CI tests 19.0, and a
# matrix still on the pre-release tests the wrong server. Comments are allowed to name them.
for wf in .github/workflows/*.yml .github/workflows/*.yaml .forgejo/workflows/*.yml .forgejo/workflows/*.yaml; do
    [ -f "$wf" ] || continue
    while IFS= read -r hit; do
        report "$wf:${hit%%:*}: PostgreSQL 19 pre-release in CI; 19.0 is released"
    done < <(sed 's/#.*$//' "$wf" | grep -nE '19(rc|beta)[0-9]')
done

if [ "$findings" -eq 0 ]; then
    if [ -n "$names_re" ]; then
        echo "  ok    public release check ($mode, ${#files[@]} files)"
    else
        echo "  ok    public release check ($mode, ${#files[@]} files; generic rules only: no private name list here)"
    fi
    exit 0
fi
echo "public release check failed: $findings finding(s) in $mode $dir" >&2
exit 1
