#!/usr/bin/env python3
"""全盘扫描「弹窗套弹窗」（2026-11-30 抽屉套抽屉整治）。

把 SwiftUI 的呈现关系建成一张图：
  弹层边 = .sheet / .fullScreenCover / .popover / .holoTopSheet（括号外的尾随闭包 = 弹出的内容）
  push 边 = .navigationDestination / NavigationLink
  内嵌边 = 页面里直接引用的子视图
然后从所有根页面出发做闭包：一个视图只要能经「弹层 →（推入/内嵌）…」到达，就算处在弹窗里；
处在弹窗里的视图再弹出的每一层，就是一条「弹窗套弹窗」。

用法：
  python3 nested_sheet_scan.py <App 源码根目录>            # 按模块汇总 + 逐页清单
  python3 nested_sheet_scan.py <App 源码根目录> --raw     # 每条命中附最短见证链
  python3 nested_sheet_scan.py <App 源码根目录> --all     # 连死代码路径一并计入

口径与局限（读数前必看）：
  · 「处在弹窗里」按任意路径判定，是上限：同一个页面既当整页、又在某条路径里被当弹窗打开时，
    它里面的弹层会被计入（例如财务整页没嵌套，但从目标详情「原始来源」弹窗里看财务时就嵌套）。
  · 不区分 iPhone / iPad 分支：iPad 上按整页呈现的路径也会被算到。
  · 默认剔除已知死代码入口（GoalJourneyTodaySections.swift 两个组件全工程无人构造）。
  · 纯静态近似，定位问题用；改之前以源码为准。
"""
import os, re, sys
from collections import defaultdict

ROOT = sys.argv[1].rstrip('/')
RAW = '--raw' in sys.argv
ALL = '--all' in sys.argv
DEAD = set() if ALL else {'GoalJourneyTodayAgenda', 'GoalJourneyTodayLinks'}

PRESENTS = {'sheet': 'modal:sheet', 'fullScreenCover': 'modal:cover',
            'popover': 'modal:popover', 'holoTopSheet': 'modal:topSheet'}
PUSHES = {'navigationDestination'}
IGNORED = {'alert', 'confirmationDialog', 'photosPicker', 'fileImporter', 'fileExporter'}
EXCLUDE_DIR = re.compile(r'(Tests?|UITests|Pods|\.build)$')
VIEW_PROTO = re.compile(r'\b(View|App)\b')
MOD_PROTO = re.compile(r'\b(ViewControllerRepresentable|ViewModifier)\b')

def match_fwd(s, i, open, close):
    d = 0
    for k in range(i, len(s)):
        c = s[k]
        if c == open: d += 1
        elif c == close:
            d -= 1
            if d == 0: return k
    return len(s) - 1

def clean_source(src):
    """注释、字符串内容抹成空格（保留换行与偏移）；#Preview 整块抹掉。"""
    out = list(src); n = len(src); previews = []
    def blank(a, b):
        for k in range(a, min(b, n)):
            if out[k] != '\n': out[k] = ' '
    def skip_string(start):
        k = start - 1; hashes = 0
        while k >= 0 and src[k] == '#': hashes += 1; k -= 1
        triple = src[start:start+3] == '"""'
        j = start + (3 if triple else 1)
        close = ('"""' if triple else '"') + '#' * hashes
        while j < n:
            if src.startswith(close, j): return j + len(close)
            c = src[j]
            if c == '\\':
                m = j + 1
                if hashes:
                    if src[m:m+1] == '#':
                        if src[m+1:m+2] == '(':
                            j = match_fwd(src, m + 1, '(', ')') + 1; continue
                        if src[m+1:m+2] == '"': j = m + 2; continue
                    j = m + 1; continue
                if src[m:m+1] == '(':
                    j = match_fwd(src, m, '(', ')') + 1; continue
                j = m + 1; continue
            if c == '\n' and not triple: return j
            j += 1
        return n
    i = 0
    while i < n:
        if src.startswith('//', i):
            j = src.find('\n', i); j = n if j < 0 else j
            blank(i, j); i = j
        elif src.startswith('/*', i):
            d = 1; j = i + 2
            while j < n and d:
                if src.startswith('/*', j): d += 1; j += 2
                elif src.startswith('*/', j): d -= 1; j += 2
                else: j += 1
            blank(i, j); i = j
        elif src.startswith('#Preview', i) and not src.startswith('#PreviewContext', i):
            previews.append(i); i += 8
        elif src[i] == '"':
            j = skip_string(i); blank(i, j); i = j
        else:
            i += 1
    s = ''.join(out); out = list(s)
    for p in previews:
        j = s.find('{', p)
        if j < 0 or j - p > 200: continue
        blank(p, match_fwd(s, j, '{', '}') + 1)
    return ''.join(out)

files = []
for dp, dn, fn in os.walk(ROOT):
    if any(EXCLUDE_DIR.search(x) for x in dp[len(ROOT):].split(os.sep)):
        dn[:] = []; continue
    files += [os.path.join(dp, f) for f in fn if f.endswith('.swift')]

MODS = r'(?:(?:private|fileprivate|internal|public|open|package|final|nonisolated|required|indirect|unowned|weak|static|@\w+(?:\((?:[^()\n]|\([^()\n]*\))*\))?)[ \t]+)*'
TYPE_RE = re.compile(r'(?m)^[ \t]*' + MODS + r'(struct|class|enum|extension|actor|protocol)[ \t]+([A-Za-z_]\w*)')
FUNC_RE = re.compile(r'\bfunc[ \t]+([A-Za-z_]\w*)[ \t]*[<(]')
VAR_RE = re.compile(r'\bvar[ \t]+([A-Za-z_]\w*)[ \t]*:[^{=\n]*\{')
CALL_RE = re.compile(r'\.[A-Za-z_]\w*[ \t]*\(|\bNavigationLink[ \t]*[{(]')
IDENT = re.compile(r'\b[A-Z]\w*\b')
WORD = re.compile(r'\b[a-z]\w*\b')

types = {}                         # name -> kind
protos = {}                        # name -> inherit clause
decls = defaultdict(list)          # file -> [(bs, be, kind, name)]
members = defaultdict(list)        # file -> [(bs, be, name, owner)]  funcs + computed vars
sites = defaultdict(list)          # file -> [dict]
text = {}

for path in files:
    src = open(path, encoding='utf-8', errors='replace').read()
    s = clean_source(src); text[path] = s
    for m in TYPE_RE.finditer(s):
        kind, name = m.group(1), m.group(2)
        if name in ('func', 'var', 'let', 'init', 'subscript'): continue
        bs = s.find('{', m.end())
        if bs < 0 or bs - m.end() > 400: continue
        decls[path].append((bs, match_fwd(s, bs, '{', '}'), kind, name))
        if name not in types or (types[name] == 'extension' and kind != 'extension'):
            types[name] = kind; protos[name] = s[m.end():bs]
    def owner_of(off, _d=decls[path]):
        best = None
        for (bs, be, kind, name) in _d:
            if bs < off < be and (best is None or bs > best[0]): best = (bs, name)
        return best[1] if best else None
    for rx in (FUNC_RE, VAR_RE):
        for m in rx.finditer(s):
            # VAR_RE 的匹配本身以 '{' 结尾（计算属性），体括号就是它；否则向后找第一个 '{'
            bs = m.end() - 1 if (rx is VAR_RE and s[m.end() - 1] == '{') else s.find('{', m.end())
            if bs < 0 or bs - m.end() > 600: continue
            members[path].append((bs, match_fwd(s, bs, '{', '}'), m.group(1), owner_of(m.start())))
    def member_of(off, _m=members[path]):
        best = None
        for (bs, be, name, owner) in _m:
            if bs < off < be and (best is None or bs > best[0]): best = (bs, name, owner)
        return best
    for m in CALL_RE.finditer(s):
        name = 'NavigationLink' if s[m.start()] != '.' else re.match(r'\.(\w+)', m.group()).group(1)
        i = m.end() - 1
        if s[i] == '(':
            lo, hi = i + 1, match_fwd(s, i, '(', ')')
        else:
            lo = hi = i
        closures = []; k = lo
        while k < hi:                      # 括号内的顶层闭包
            if s[k] == '{':
                e = match_fwd(s, k, '{', '}'); closures.append((k, e)); k = e + 1
            else: k += 1
        k = hi + 1                          # 括号外的尾随闭包：{} / label: {} / label: (x) in {}
        if s[i] == '{': k = i
        for _ in range(6):
            while k < len(s) and s[k] in ' \t\n': k += 1
            if k < len(s) and s[k] == '{':
                e = match_fwd(s, k, '{', '}'); closures.append((k, e)); k = e + 1; continue
            m2 = re.match(r'[a-z]\w*[ \t]*:[ \t\n]*(?:[#@]?\w+(?:<[^{}\n]*>)?[ \t\n]*)?\{', s[k:k + 160])
            if not m2: break
            b = k + m2.end() - 1
            e = match_fwd(s, b, '{', '}'); closures.append((b, e)); k = e + 1
        owner = owner_of(m.start())
        sites[path].append(dict(name=name, off=m.start(), line=s.count('\n', 0, m.start()) + 1,
                                closures=closures, owner=owner, member=member_of(m.start())))

def is_view(n): return n in types and types[n] not in ('extension', 'protocol') and VIEW_PROTO.search(protos.get(n, ''))
def is_node(n): return n in types and types[n] not in ('extension', 'protocol') and (VIEW_PROTO.search(protos.get(n, '')) or MOD_PROTO.search(protos.get(n, '')))
views = {n for n in types if is_view(n)}
nodes = {n for n in types if is_node(n)}

def src_key(owner, member):
    """弹层挂在谁身上：视图类型=视图本身；非视图(扩展View/工厂)=「类型.成员」"""
    if owner and is_node(owner): return owner
    base = owner or '〈文件级〉'
    return base + '.' + (member[1] if member else '〈顶层〉')

def is_view_ext(n): return n in nodes   # extension X where X is a view node

edges = []
def add(kind, src, targets, path, line, mod):
    targets = {t for t in targets if t in nodes and t != src}
    if not src or not targets: return
    for e in edges:
        if e['kind'] == kind and e['src'] == src and e['file'] == path and e['line'] == line and e['mod'] == mod:
            e['targets'] |= targets; return
    edges.append(dict(kind=kind, src=src, targets=set(targets), file=path, line=line, mod=mod))

# 直接视图引用 + 同类型成员引用(some View 计算属性/构造函数)的间接解析
member_refs = defaultdict(set)     # (owner, memberName) -> 直接引用的视图
member_calls = defaultdict(set)    # (owner, memberName) -> 成员体内出现的小写标识符
for path in files:
    s = text[path]
    for (bs, be, name, owner) in members[path]:
        body = s[bs:be + 1]
        member_refs[(owner, name)] |= set(IDENT.findall(body)) & nodes
        member_calls[(owner, name)] = set(WORD.findall(body))
def closure_targets(path, a, b, owner):
    s = text[path]; body = s[a:b + 1]
    out = set(IDENT.findall(body)) & nodes
    # 间接内容（.sheet { someComputedContent }）：只沿「同一类型的成员调同类型的成员」追下去
    frontier = [(owner, w) for w in set(WORD.findall(body)) if (owner, w) in member_refs]
    seen = set()
    while frontier and len(seen) < 40:
        o, w = frontier.pop()
        if (o, w) in seen: continue
        seen.add((o, w))
        out |= member_refs[(o, w)]
        frontier += [(o, w2) for w2 in member_calls.get((o, w), set()) if (o, w2) in member_refs and (o, w2) not in seen]
    return out

present_ranges = defaultdict(list)
for path, ss in sites.items():
    for st in ss:
        kind = PRESENTS.get(st['name']) or ('push' if st['name'] in PUSHES or st['name'] == 'NavigationLink' else 'contain')
        owner = st['owner']
        if owner and types.get(owner) == 'extension' and owner not in nodes: owner_is_view = False
        else: owner_is_view = bool(owner and is_node(owner))
        key = owner if owner_is_view else src_key(owner, st['member'])
        pick = len(st['closures']) - 1 if kind.startswith('modal') or kind == 'push' else None
        if st['name'] == 'NavigationLink': pick = 0
        for ci, (a, b) in enumerate(st['closures']):
            if ci == pick:
                present_ranges[path].append((a, b))
                add(kind, key, closure_targets(path, a, b, key if owner_is_view else owner), path, st['line'], st['name'])
            else:
                add('contain', key, closure_targets(path, a, b, key if owner_is_view else owner), path, st['line'], st['name'])
        if kind.startswith('modal') and not st['closures']:
            add(kind, key, set(), path, st['line'], st['name'])

# 视图类型的直接内嵌引用
for path in files:
    s = text[path]
    for m in IDENT.finditer(s):
        nm = m.group()
        if nm not in nodes: continue
        if any(a < m.start() < b for (a, b) in present_ranges[path]): continue
        best = None
        for (bs, be, name, owner) in members[path]:
            if bs < m.start() < be and (best is None or bs > best[0]): best = (bs, name, owner)
        owner = None
        bd = -1
        for (bs, be, kind, name) in decls[path]:
            if bs < m.start() < be and bs > bd: owner, bd = name, bs
        if owner and is_node(owner): key = owner
        else: key = src_key(owner, best)
        add('contain', key, {nm}, path, s.count('\n', 0, m.start()) + 1, 'inline')

# 非视图类型的「会弹层的成员」被别处调用 -> 调用方连到该成员
helper_nodes = {e['src'] for e in edges if '.' in e['src'] and e['src'].split('.')[0] not in nodes}
CALLNAME = re.compile(r'(?:\.|\b)([a-z]\w*)[ \t]*\(')
STATICREF = re.compile(r'\b([A-Z]\w*)\.([a-z]\w*)')
for path in files:
    s = text[path]
    for rx in (CALLNAME, STATICREF):
        for m in rx.finditer(s):
            name = m.group(1) if rx is CALLNAME else m.group(1) + '.' + m.group(2)
            if rx is CALLNAME: cands = {h for h in helper_nodes if h.split('.', 1)[1] == name}
            else: cands = {name} & helper_nodes
            if not cands: continue
            owner, bd = None, -1
            for (bs, be, kind, n2) in decls[path]:
                if bs < m.start() < be and bs > bd: owner, bd = n2, bs
            best = None
            for (bs, be, n2, o2) in members[path]:
                if bs < m.start() < be and (best is None or bs > best[0]): best = (bs, n2, o2)
            if owner and is_node(owner): key = owner
            else: key = src_key(owner, best)
            add('contain', key, cands - {key}, path, s.count('\n', 0, m.start()) + 1, 'fn:' + name)

ctx = {}
for e in edges:
    if e['kind'].startswith('modal'):
        for t in e['targets']: ctx.setdefault(t, (e['src'], e['kind'].replace('modal:', ''), e['file'], e['line']))
changed = True
while changed:
    changed = False
    for e in edges:
        if e['kind'] in ('contain', 'push') and e['src'] in ctx:
            for t in e['targets']:
                if t not in ctx:
                    ctx[t] = (e['src'], e['kind'], e['file'], e['line']); changed = True


# 剔除死代码入口后重算闭包
edges = [e for e in edges if e['src'] not in DEAD and not (e['targets'] & DEAD)]
ctx = {}
for e in edges:
    if e['kind'].startswith('modal'):
        for t in e['targets']: ctx.setdefault(t, (e['src'], e['kind'].replace('modal:', ''), e['file'], e['line']))
changed = True
while changed:
    changed = False
    for e in edges:
        if e['kind'] in ('contain', 'push') and e['src'] in ctx:
            for t in e['targets']:
                if t not in ctx:
                    ctx[t] = (e['src'], e['kind'], e['file'], e['line']); changed = True

def chain(node):
    out = []
    while node in ctx and len(out) < 14:
        p, how, f, l = ctx[node]
        out.append('%s ─%s→ %s' % (p, how, node)); node = p
    return out[::-1]

rel = lambda p: p[len(ROOT):].lstrip('/')
def loc(f, l): return rel(f).replace('Views/', '') + ':' + str(l)
flagged = [e for e in edges if e['kind'].startswith('modal') and e['src'] in ctx and e['targets']]
modal_total = sum(1 for e in edges if e['kind'].startswith('modal'))
print('弹层呈现点 %d 处，其中处在弹窗里（弹窗套弹窗）%d 处' % (modal_total, len(flagged)))
if RAW:
    for e in sorted(flagged, key=lambda e: (e['file'], e['line'])):
        print('[%s] %s ─%s→ %s' % (loc(e['file'], e['line']), e['src'], e['kind'].replace('modal:', ''), '/'.join(sorted(e['targets']))))
        print('     ◂ ' + '  '.join(chain(e['src'])))
    sys.exit(0)

def entry_of(e):
    p = [x for x in chain(e['src']) if '─sheet→ ' in x or '─cover→ ' in x or '─popover→ ' in x or '─topSheet→ ' in x]
    return p[0] if p else '?'
by_page = defaultdict(list)
for e in flagged: by_page[e['src']].append(e)
by_module = defaultdict(list)
for page, items in by_page.items():
    by_module[loc(items[0]['file'], 0).split('/')[0]].append((len(items), page, items[0]['file'], items))
def short_entry(x): return x.split(' [')[0].replace(' ─', '─').replace('→ ', '→')
for module, pages in sorted(by_module.items(), key=lambda kv: -sum(n for n, *_ in kv[1])):
    ents = defaultdict(int)
    for (_, _, _, items) in pages:
        for e in items: ents[short_entry(entry_of(e))] += 1
    print('\n【%s】%d 处   所在弹窗: %s' % (module, sum(n for n, *_ in pages),
          '; '.join('%s(%d)' % (k, v) for k, v in sorted(ents.items(), key=lambda kv: -kv[1])[:4])))
    for (n, page, f, items) in sorted(pages, key=lambda x: -x[0]):
        tg = sorted({t for e in items for t in e['targets']})
        print('   %2d  %s → %s' % (n, page + ' [' + loc(f, items[0]['line']).rsplit(':', 1)[0] + ']', ', '.join(tg)[:160]))
