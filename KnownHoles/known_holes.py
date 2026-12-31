"""Makes the list of versions with a known security hole, for every Mac app that can be linked to security reports.

    known_holes.py cves.zip cask.json kev.json > known-holes.json

Nobody checks the links by hand, so a report only counts when the maker, the product and the way of counting all fit.
Doubt means leaving it out: a missing warning is better than a false one.
"""
import collections, functools, json, multiprocessing, re, sys, zipfile
from urllib.parse import urlparse

# Websites with the work of many makers, so they say nothing about who made an app.
HOSTING = {
    "github.com", "github.io", "githubusercontent.com", "gitlab.com", "sourceforge.net", "bitbucket.org", "codeberg.org", "archive.org",
    "amazonaws.com", "cloudfront.net", "googleapis.com", "windows.net", "azureedge.net", "digitaloceanspaces.com", "backblazeb2.com", "r2.dev",
    "jsdelivr.net", "netlify.app", "vercel.app", "dropbox.com", "notion.site", "npmjs.com", "pypi.org", "wordpress.org",
    "zerodayinitiative.com", "vulncheck.com", "vuldb.com", "patchstack.com", "talosintelligence.com", "seclists.org", "openwall.com",
}
# Many reports about others point to these, but an app from there is their own.
SHARED_SITES = HOSTING | {
    "google.com", "apple.com", "microsoft.com", "cisco.com", "ibm.com", "oracle.com",
}
COMPANY_WORDS = set("inc llc ltd limited gmbh ag bv corp corporation company co communications foundation project team software technologies labs the by org hq".split())
# Words that don't tell two products of one maker apart.
PLAIN_WORDS = set("""for the and on a mac macos osx os x darwin windows linux apple silicon arm64 aarch64 x64 x86 amd64 universal desktop portable client clients
    host remote workplace quicksupport app apps application applications software version edition community full stable latest release signed
    install installer setup dmg zip pkg based chromium ltsc 365""".split())
OTHER_PRODUCT = re.compile(r"\b(android|ios|ipad\w*|windows|linux|server|plug-?ins?|extensions?|extended stable|sdk|library|updater|driver|firmware|web|vdi|rooms?)\b", re.I)
MAC = re.compile(r"mac ?os|\bos x\b|\b(for|on) (a )?macs?\b", re.I)  # not "MAC address"
NAMED_FOR_MAC = re.compile(r"(?i:\bmac(\s?os)?\b)|[a-z]Mac(OS)?\b")  # "FortiClientMac", not "Pharmacy"
OTHER_SYSTEM = re.compile(r"\b(windows|linux|android|ios|ipados)\b", re.I)
# They only report on plugins for WordPress, which often share their name with an app.
WORDPRESS_REPORTERS = {"Patchstack", "Wordfence", "WPScan"}


def number(text):
    """(1, 20, 3) for "v1.20.3-beta", None when it doesn't start with a version."""
    text = str(text).strip()
    match = re.match(r"v?(\d+(?:\.\d+)*)", text)
    return tuple(map(int, match[1].split("."))) if match and not re.match(r"\d{4}-\d\d-\d\d", text) else None


def after(version):
    """The first version after this one. 7.4.3.4323 is still 7.4.3, but 7.4.1 is not 7.4."""
    return version[:-1] + (version[-1] + 1,) if len(version) > 2 else version + (0,) * (3 - len(version)) + (1,)


def strip(version):
    while version and version[-1] == 0:
        version = version[:-1]
    return version


def limit(text, included=False):
    """Where a range ends: the first version that is no longer in it."""
    version = number(re.sub(r"^[<=\s]+|^version\s+", "", str(text or ""), flags=re.I))
    if version and re.search(r"\d\.?[*x]$", str(text)): return version[:-1] + (version[-1] + 1,)  # all of 140.*
    return after(version) if version and included else version


def signs(text):
    """Words such as "before 1.2" and "1.2 and earlier" as signs."""
    text = re.sub(r"\b(before|prior to|earlier than|lower than|less than|below)\s+(version\s+)?(?=v?\d)", "< ", text, flags=re.I)
    text = re.sub(r"\b(up to|through)(\s+and including)?\s+(version\s+)?(?=v?\d)", "<= ", text, flags=re.I)
    return re.sub(r"(v?\d[\w.\-]*)\s+(and|or)\s+(earlier|below|prior|older|lower)\b", r"<= \1", text, flags=re.I)


def ranges(entries):
    """The affected versions of one report as [(first, first that is fixed)]. A range without an end is unclear, so it is left out."""
    found = []
    affected = [e for e in entries if e.get("status") == "affected"]
    for entry in affected:
        text = signs(str(entry.get("version", "")))
        start = number(re.sub(r"^[a-z]+\s+", "", text, flags=re.I))
        fixed = next((number(c.get("at")) for c in entry.get("changes") or [] if c.get("status") == "unaffected"), None)
        if conditions := re.findall(r"(>=|<=|<|>|=)\s*(v?\d[\w.\-]*)", text):
            first = start or ()
            for sign, version in conditions:
                if not number(version): break
                if sign == ">=": first = number(version)
                elif sign == ">": first = after(number(version))
                elif sign == "=": found.append((number(version), number(version) + (0, 0, 1)))
                else:
                    found.append((first, limit(version, included=sign == "<=")))
                    first = ()
        elif end := fixed or limit(entry.get("lessThan")) or limit(entry.get("lessThanOrEqual"), included=True): found.append((start or (), end))
        elif start and not entry.get("lessThan") and not entry.get("lessThanOrEqual"): found.append((start, start + (0, 0, 1)))
    if not affected:
        # Mozilla only says what is safe: 140.8 up to 140.*, and everything from 148.
        safe = sorted((number(e["version"]), str(e.get("lessThanOrEqual") or "*")) for e in entries if e.get("status") == "unaffected" and number(e.get("version")))
        first = ()
        for version, end in safe:
            found.append((first, version))
            first = limit(end, included=True)
            if not first: break
        else: found = []
    found = [(strip(a), strip(b)) for a, b in found]
    # Some write "1.83.10, less than 1.83.10" for everything before it.
    return [(() if a == b else a, b) for a, b in found if b and a <= b]


def runs_on_mac(product, platforms, text):
    if platforms: return any("mac" in p or p in ("all", "desktop", "multi-platform", "unknown") for p in map(str.lower, platforms))
    if NAMED_FOR_MAC.search(product): return True
    # Later sentences often name a system only as an example of what can go wrong.
    return not OTHER_SYSTEM.search(re.split(r"\.\s", text)[0]) or bool(MAC.search(text))


@functools.lru_cache(None)
def words(text):
    text = re.sub(r"([a-z])([A-Z][a-z])", r"\1 \2", text)
    text = re.sub(r"(?<=[a-z])mac(os)?\b", "", text, flags=re.I).lower().replace(".", "").replace("+", " plus")
    # Without years and version numbers.
    return tuple(w for w in re.split(r"[^a-z0-9]+", text) if w and not re.fullmatch(r"20[12]\d|v?\d{3,}", w))


@functools.lru_cache(None)
def plain(name):
    """The name as it is written, without "for Mac"."""
    return re.sub(r"[^a-z0-9]", "", re.sub(r"\b(for )?mac(os)?\b|mac(os)?$", "", name, flags=re.I).lower())


@functools.lru_cache(None)
def maker(vendor):
    parts = [w for w in re.split(r"[^a-z0-9]+", vendor.lower()) if w]
    return "".join(w for w in parts if w not in COMPANY_WORDS) or "".join(parts)


def site(address):
    host = (urlparse(address).hostname or "").lower().split(".")
    return ".".join(host[-3:] if len(host) > 2 and len(host[-1]) == 2 and host[-2] in ("co", "com", "org", "ac", "gov") else host[-2:])


def repositories(addresses):
    return {f"{owner}/{name.removesuffix('.git')}".lower() for a in addresses for owner, name in re.findall(r"https://github\.com/([\w.-]+)/([\w.-]+)", a)}


class Product:
    """What all reports about one product say together."""
    def __init__(self):
        self.reports, self.last, self.mac = 0, "", False
        self.unclear = ""  # when the last report came out that doesn't say which versions
        self.sites, self.repos = collections.Counter(), collections.Counter()
        self.holes = []  # (CVE, published, ranges)

    def add(self, other):
        self.reports += other.reports; self.last = max(self.last, other.last); self.mac |= other.mac; self.unclear = max(self.unclear, other.unclear)
        self.sites += other.sites; self.repos += other.repos; self.holes += other.holes


def read(path, part, parts):
    products = collections.defaultdict(Product)
    archive = zipfile.ZipFile(path)
    # Older holes are about versions nobody runs anymore.
    for name in [n for n in archive.namelist() if re.search(r"CVE-(2019|20[2-9]\d)-\d+\.json$", n)][part::parts]:
        report = json.loads(archive.read(name))
        info, main = report.get("cveMetadata", {}), report.get("containers", {}).get("cna", {})
        if info.get("state") != "PUBLISHED" or {"disputed", "exclusively-hosted-service"} & set(main.get("tags") or []): continue
        if main.get("providerMetadata", {}).get("shortName") in WORDPRESS_REPORTERS: continue
        published = info.get("datePublished", "")[:10]
        links = [r.get("url", "") for r in main.get("references") or []]
        text = next((d.get("value", "") for d in main.get("descriptions") or [] if d.get("lang", "").startswith("en")), "")
        for entry in main.get("affected") or []:
            name = str(entry.get("product", "")).strip()
            product = products[str(entry.get("vendor", "")).strip(), name]
            product.reports += 1
            product.last = max(product.last, published)
            product.sites.update({site(a) for a in links})
            product.repos.update(repositories(links + [entry.get("repo") or ""]))
            product.mac |= bool(NAMED_FOR_MAC.search(" ".join([name, *(entry.get("platforms") or [])])) or MAC.search(text))
            if not runs_on_mac(name, entry.get("platforms"), text): continue
            if found := ranges(entry.get("versions") or []): product.holes.append((info["cveId"], published, found))
            else: product.unclear = max(product.unclear, published)
    return dict(products)


def read_all(path, parts=multiprocessing.cpu_count()):
    products = collections.defaultdict(Product)
    with multiprocessing.Pool(parts) as pool:
        for some in pool.starmap(read, [(path, n, parts) for n in range(parts)]):
            for key, product in some.items(): products[key].add(product)
    return {key: p for key, p in products.items() if p.holes}


def counts_alike(product, latest):
    """Whether the fixed versions look like versions of an app that is now at `latest`."""
    fixes = [(published, end) for _, published, found in product.holes for _, end in found]
    fixes = [end for published, end in fixes if published >= "2025"] or [end for _, end in fixes]
    latest = strip(number(latest) or ())
    if not latest: return False
    fitting = [f for f in fixes if f <= after(latest) or f[:len(latest)] == latest]
    return len(fitting) >= 0.8 * len(fixes) and max(fitting)[0] >= latest[0] - max(3, 0.3 * latest[0])


class Linker:
    def __init__(self, products):
        self.products = products
        self.by_site, self.by_repo, self.by_maker = (collections.defaultdict(set) for _ in range(3))
        for key, p in products.items():
            if p.last < "2023": continue
            for s, n in p.sites.items():
                if s not in SHARED_SITES and n >= 0.2 * p.reports: self.by_site[s].add(key)
            for r in self.own_repos(p): self.by_repo[r].add(key)
            self.by_maker[maker(key[0])].add(key)

    @staticmethod
    def own_repos(product): return {r for r, n in product.repos.items() if n >= 0.3 * product.reports}

    def link(self, names, sites, repos, latest):
        """The products in the reports that are this app."""
        owners = {s.split(".")[0].replace("-", "") for s in sites}
        near = set().union(*(self.by_repo[r] for r in repos), *(self.by_site[s] for s in sites - SHARED_SITES), *(self.by_maker[o] for o in owners))
        return {key for key in near if self.same_product(key, names, owners, repos) and counts_alike(self.products[key], latest)}

    def same_product(self, key, names, owners, repos):
        vendor, name = key
        own = self.own_repos(self.products[key])
        # A maker can have a server and an app with the same name in two repositories, such as draw.io.
        if repos and own and not repos & own: return False
        if plain(name) in map(plain, names): return True
        def other(name): return OTHER_PRODUCT.search(re.sub(r"([a-z])([A-Z])", r"\1 \2", name))
        if other(name) and not NAMED_FOR_MAC.search(name) and not any(map(other, names)): return False
        brand = {*words(vendor), maker(vendor), *owners}
        def telling(ws): return "".join(w for w in ws if w not in PLAIN_WORDS)
        def without_brand(ws): return "".join(w for w in ws if w not in PLAIN_WORDS and w not in brand)
        # "TeamViewer | Full Client": when no telling word is left, the maker's name has to be the name of the app.
        rest, whole = without_brand(words(name)), telling(words(name)) or maker(vendor)
        return any((rest and without_brand(n) == rest) or telling(n) == whole for n in map(words, names)) or whole in {telling(words(r.split("/")[1])) for r in repos & own}


def strings(value):
    if isinstance(value, str): return [value]
    return [s for v in (value.values() if isinstance(value, dict) else value if isinstance(value, list) else []) for s in strings(v)]


def link_casks(casks, linker):
    casks = [c for c in casks if "@" not in c["token"] and not c.get("disabled") and number(c.get("version"))]
    links, packages = {}, collections.defaultdict(set)
    for cask in casks:
        cleanup = [a[k] for a in cask["artifacts"] for k in ("uninstall", "zap") if k in a]
        apps = [a.removesuffix(".app") for x in cask["artifacts"] for a in strings(x.get("app", []))] + [m[1] for s in strings(cleanup) if (m := re.fullmatch(r"/Applications/([^/*]+)\.app", s))]
        names = [*cask["name"], *apps, cask["token"].replace("-", " ")]
        addresses = [cask.get("homepage") or "", cask.get("url") or ""]
        file = re.sub(r"[-_ ]?v?\d+([._]\d+)+.*|%20", " ", addresses[1].split("?")[0].rsplit("/", 1)[-1])
        installed = {p for use in cleanup for u in use for p in strings(u.get("pkgutil", []))}
        for package in installed: packages[package].add(cask["token"])
        # Bundle IDs start with the maker's website. Only those of its own packages or with its name, because a cask also cleans up after others.
        tellings = {"".join(words(n)) for n in names} - {""}
        ids = {i for s in strings(cask["artifacts"]) for i in re.findall(r"\b[a-z]{2,4}\.[A-Za-z0-9-]+\.[A-Za-z0-9.-]+", s) if i in installed or any(t in "".join(words(i)) for t in tellings)}
        sites = {site(a) for a in addresses if a} - HOSTING | {".".join(reversed(i.lower().split(".")[:2])) for i in ids}
        links[cask["token"]] = linker.link([*names, file], sites, repositories(addresses), cask["version"])
    # A suite and its separate apps install the same packages: the reports about Office are also about Word.
    versions = {c["token"]: c["version"] for c in casks}
    shared = collections.defaultdict(set)
    for tokens in packages.values():
        for token in tokens: shared[token] |= tokens - {token}
    return {token: found | {key for other in shared[token] for key in links[other] if counts_alike(linker.products[key], versions[token])} for token, found in links.items()}


def merge(found):
    merged = []
    for first, end in sorted(found):
        if merged and first <= merged[-1][1]: merged[-1] = (merged[-1][0], max(merged[-1][1], end))
        else: merged.append((first, end))
    return [[".".join(map(str, first)) or "0", ".".join(map(str, end))] for first, end in merged]


def entry(products, exploited, latest=None):
    """All holes together, and those that are used in attacks one by one."""
    # Fixed in a major version that doesn't exist: counted in another way, or brand new.
    def exists(end): return not latest or end[0] <= latest[0]
    holes = [(cve, published, [r for r in found if exists(r[1])]) for p in products for cve, published, found in p.holes]
    attacks = collections.defaultdict(list)
    for cve, _, found in holes:
        if cve in exploited: attacks[cve] += found
    # The version with the last fix came out after every older report, so only a newer report without a usable version leaves doubt.
    doubts = [p.unclear for p in products] + [published for p in products for _, published, found in p.holes for _, end in found if not exists(end)]
    newest = max(((end, published) for _, published, found in holes for _, end in found), default=((), ""))[1]
    return {"versions": merge([r for _, _, found in holes for r in found]), "unclear": max(doubts) > newest,
            "exploited": {cve: merge(found) for cve, found in sorted(attacks.items()) if found}}


def app_key(vendor, name):
    """Patchino makes the same key from the bundle ID and the name of an app."""
    owner, name = maker(vendor), plain(name)
    return f"{owner}/{name.removeprefix(owner) or name}"


def make(products, casks, exploited):
    linker = Linker(products)
    versions = {c["token"]: strip(number(c["version"]) or ()) for c in casks}
    result = {"until": max(p.last for p in products.values()), "casks": {}, "apps": {}}
    for token, keys in link_casks(casks, linker).items():
        if keys and (found := entry([products[k] for k in keys], exploited, versions[token]))["versions"]: result["casks"][token] = found
    # Apps outside the catalog, such as those of Apple. The way of counting is checked on the Mac, where the version is known.
    others = collections.defaultdict(list)
    for (vendor, name), product in products.items():
        if (product.mac or vendor == "Apple") and product.last >= "2023" and (NAMED_FOR_MAC.search(name) or not OTHER_PRODUCT.search(name)): others[app_key(vendor, name)].append(product)
    for key, found in others.items():
        if re.fullmatch(r"(?!na/)[^/]+/.+", key): result["apps"][key] = entry(found, exploited)
    return result


def main(cves, casks, kev):
    exploited = {v["cveID"] for v in json.load(open(kev))["vulnerabilities"]}
    result = make(read_all(cves), json.load(open(casks)), exploited)
    # A source that changed or came in half would quietly remove warnings. Failing keeps yesterday's file.
    missing = {"firefox", "google-chrome", "microsoft-word", "teamviewer", "visual-studio-code", "zoom"} - result["casks"].keys()
    if missing or len(result["casks"]) < 200 or len(exploited) < 1000: sys.exit(f"Too little found: {len(result['casks'])} casks, {len(exploited)} exploited, without {missing}")
    json.dump(result, sys.stdout, separators=(",", ":"), sort_keys=True)
    print(f"{len(result['casks'])} casks, {len(result['apps'])} other apps", file=sys.stderr)


if __name__ == "__main__": main(*sys.argv[1:])
