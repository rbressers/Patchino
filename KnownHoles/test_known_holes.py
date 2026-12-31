"""python3 -m unittest discover KnownHoles"""
import json, os, tempfile, unittest, zipfile
import known_holes as job


def affected(version, **more): return {"status": "affected", "version": version, **more}


class Ranges(unittest.TestCase):
    def test_every_way_of_writing(self):
        for entries, expected in [
            ([affected("0", lessThan="4.11.0")], [((), (4, 11))]),
            ([affected("7.4.0", lessThanOrEqual="7.4.3")], [((7, 4), (7, 4, 4))]),  # 7.4.3.4323 is still 7.4.3
            ([affected("0", lessThanOrEqual="7.4")], [((), (7, 4, 0, 1))]),  # 7.4.1 is not
            ([affected(">= 1.0, < 1.2.3"), affected(">= 2.0, <= 2.0.4")], [((1,), (1, 2, 3)), ((2,), (2, 0, 5))]),
            ([affected("1.83.10", lessThan="1.83.10")], [((), (1, 83, 10))]),
            ([affected("0", lessThanOrEqual="0.8.8", changes=[{"at": "0.8.9", "status": "unaffected"}])], [((), (0, 8, 9))]),
            ([affected("2.0.1")], [((2, 0, 1), (2, 0, 1, 0, 0, 1))]),
            ([{"status": "unaffected", "version": "140.8", "lessThanOrEqual": "140.*"}, {"status": "unaffected", "version": "148", "lessThanOrEqual": "*"}], [((), (140, 8)), ((141,), (148,))]),
            ([affected("26.2", lessThan="< 26.2.7")], [((26, 2), (26, 2, 7))]),
            ([affected("7.13.x", lessThan="7.13.0")], [((), (7, 13))]),
            ([affected("6.0", lessThanOrEqual="6.0.*")], [((6,), (6, 1))]),
            ([affected("version 20.1.1 (55740)")], [((20, 1, 1), (20, 1, 1, 0, 0, 1))]),
            ([affected("before 3.2")], [((), (3, 2))]), ([affected("3.2.1 and earlier")], [((), (3, 2, 2))]), ([affected("1.0 through 2.0.4")], [((1,), (2, 0, 5))]),
            # Unclear, so no range.
            ([affected("unspecified")], []), ([affected("see references")], []), ([affected("1.0", lessThan="*")], []), ([affected(">= 3.0")], []), ([affected("2024-10-03")], []),
        ]:
            with self.subTest(entries): self.assertEqual(job.ranges(entries), expected)

    def test_merges(self):
        self.assertEqual(job.merge([((3,), (3, 2)), ((), (1, 5)), ((1, 2), (2,))]), [["0", "2"], ["3", "3.2"]])


class Systems(unittest.TestCase):
    def test_only_mac(self):
        for product, platforms, text, expected in [
            ("Reader", ["Windows", "MacOS"], "", True), ("Reader", ["Windows"], "A hole on macOS.", False),
            ("RustDesk", None, "RustDesk's Windows clipboard redirection copies too much.", False),
            ("Zettlr", None, "Zettlr before 4.11.0 fails to validate links. They can leak hashes on Windows.", True),
            ("Office 365 for Mac", None, "Heap overflow in Windows GDI+.", True), ("Phone", None, "Spoofs a MAC address on Android.", False),
        ]:
            with self.subTest(product): self.assertEqual(job.runs_on_mac(product, platforms, text), expected)


def cask(token, name, version, homepage, url, *artifacts): return dict(token=token, name=[name], version=version, homepage=homepage, url=url, artifacts=list(artifacts))


class Links(unittest.TestCase):
    """The whole job on a few reports: which app gets which hole."""
    reports = [
        # vendor, product, fixed in, reference, reporter
        ("Mozilla", "Firefox", "162.0.1", "https://bugzilla.mozilla.org/1", "mozilla"),
        ("Canva", "Affinity", "3.3.1", "https://trust.canva.com/1", "Canva"),
        ("jgraph", "drawio-desktop", "31.5.2", "https://github.com/jgraph/drawio-desktop/security/advisories/1", "GitHub_M"),
        ("jgraph", "drawio", "32.0.0", "https://github.com/jgraph/drawio/security/advisories/1", "GitHub_M"),
        ("TeamViewer", "Full Client", "15.85", "https://www.teamviewer.com/1", "TV"),
        # One of many has a version that doesn't exist.
        *[("Microsoft", "Microsoft Office LTSC for Mac 2024", "16.118.26120614", "https://msrc.microsoft.com/1", "microsoft")] * 5,
        ("Microsoft", "Microsoft Office LTSC for Mac 2024", "5215.1000", "https://msrc.microsoft.com/2", "microsoft"),
        ("Microsoft", "Windows App for Mac", "11.4.6", "https://msrc.microsoft.com/3", "microsoft"),
        ("Facebook", "WhatsApp Desktop for Mac", "2.26.23", "https://www.whatsapp.com/1", "facebook"),
        ("Smb4K project", "Smb4K", "4.0.8", "https://kde.org/1", "mitre"),
        ("Brave", "Brave", "0.8.9", "https://patchstack.com/1", "Patchstack"),
        ("Apple", "Safari", "27.3.1", "https://support.apple.com/1", "apple"),
        ("Fortinet", "FortiClientMac", "7.4.8", "https://fortiguard.fortinet.com/1", "fortinet"),
        ("Fortinet", "FortiClientWindows", "7.4.9", "https://fortiguard.fortinet.com/2", "fortinet"),
    ]
    casks = [
        cask("firefox", "Mozilla Firefox", "162.0.2", "https://www.mozilla.org/firefox/", "https://cdn.mozilla.net/x.dmg", {"app": ["Firefox.app"]}),
        cask("affinity", "Affinity", "3.3.4,5118", "https://www.affinity.studio/", "https://x.s3.amazonaws.com/a.zip", {"app": ["Affinity.app"]}, {"zap": [{"trash": ["~/Library/Preferences/com.canva.affinity.plist"]}]}),
        cask("drawio", "draw.io Desktop", "33.0.9", "https://www.diagrams.net/", "https://github.com/jgraph/drawio-desktop/releases/download/v33.0.9/x.dmg", {"app": ["draw.io.app"]}),
        cask("teamviewer", "TeamViewer", "15.85.6", "https://www.teamviewer.com/", "https://dl.teamviewer.com/x.pkg", {"pkg": ["x.pkg"]}),
        cask("microsoft-office", "Microsoft Office", "16.118.26121929", "https://www.microsoft.com/", "https://x/y.pkg", {"uninstall": [{"pkgutil": ["com.microsoft.package.Microsoft_Word.app"]}]}),
        cask("microsoft-word", "Microsoft Word", "16.118.26121929", "https://www.microsoft.com/", "https://x/z.pkg", {"uninstall": [{"pkgutil": "com.microsoft.package.Microsoft_Word.app"}]}),
        cask("windows-app", "Windows App", "11.4.5", "https://aka.ms/WindowsApp", "https://x/w.pkg", {"uninstall": [{"pkgutil": "com.microsoft.rdc.macos"}]}),
        cask("whatsapp", "WhatsApp", "27.1.19", "https://www.whatsapp.com/", "https://web.whatsapp.com/x.zip", {"app": ["WhatsApp.app"]}),
        cask("krita", "Krita", "5.3.5", "https://krita.org/", "https://download.kde.org/krita.dmg", {"app": ["krita.app"]}),
        cask("brave-browser", "Brave", "1.101.68", "https://brave.com/", "https://brave.com/x.dmg", {"app": ["Brave Browser.app"]}),
    ]

    @classmethod
    def setUpClass(cls):
        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "cves.zip")
            with zipfile.ZipFile(path, "w") as archive:
                for n, (vendor, product, fixed, link, reporter) in enumerate(cls.reports):
                    main = dict(providerMetadata={"shortName": reporter}, references=[{"url": link}], descriptions=[{"lang": "en", "value": "A hole."}],
                                affected=[dict(vendor=vendor, product=product, versions=[affected("0", lessThan=fixed)])])
                    archive.writestr(f"cves/CVE-2026-{1000 + n}.json", json.dumps(dict(cveMetadata=dict(cveId=f"CVE-2026-{1000 + n}", state="PUBLISHED", datePublished="2026-12-01"), containers={"cna": main})))
            cls.found = job.make(job.read(path, 0, 1), cls.casks, {"CVE-2026-1000"})

    def test_right_and_wrong_links(self):
        self.assertEqual({token: e["versions"] for token, e in self.found["casks"].items()}, {
            "firefox": [["0", "162.0.1"]], "affinity": [["0", "3.3.1"]], "drawio": [["0", "31.5.2"]], "teamviewer": [["0", "15.85"]],
            "microsoft-office": [["0", "16.118.26120614"]], "microsoft-word": [["0", "16.118.26120614"]], "windows-app": [["0", "11.4.6"]],
        })

    def test_doubt(self):
        def product(*holes, unclear=""):
            p = job.Product(); p.holes = list(holes); p.unclear = unclear
            return p
        old, new = ("CVE-1", "2026-01-01", [((), (1, 5))]), ("CVE-2", "2026-03-01", [((), (2, 1))])
        for made, expected in [(product(old), False), (product(old, unclear="2025-01-01"), False), (product(old, unclear="2026-02-01"), True), (product(old, new, unclear="2026-02-01"), False)]:
            self.assertEqual(job.entry([made], set(), (2, 3))["unclear"], expected)
        # Fixed in a major version that the catalog doesn't have yet.
        self.assertEqual(job.entry([product(old, new)], set(), (1, 9)), {"versions": [["0", "1.5"]], "unclear": True, "exploited": {}})

    def test_exploited(self):
        self.assertEqual(self.found["casks"]["firefox"]["exploited"], {"CVE-2026-1000": [["0", "162.0.1"]]})
        self.assertEqual(self.found["casks"]["affinity"]["exploited"], {})

    def test_apps_outside_the_catalog(self):
        self.assertEqual(self.found["apps"]["apple/safari"]["versions"], [["0", "27.3.1"]])
        self.assertEqual(self.found["apps"]["fortinet/forticlient"]["versions"], [["0", "7.4.8"]])

    def test_keys(self):  # the same examples as in PatchinoTests.swift
        for vendor, name, key in [("Apple", "Safari", "apple/safari"), ("Fortinet", "FortiClientMac", "fortinet/forticlient"), ("Microsoft", "Microsoft Remote Desktop", "microsoft/remotedesktop"), ("Nextcloud", "Nextcloud", "nextcloud/nextcloud")]:
            self.assertEqual(job.app_key(vendor, name), key)


if __name__ == "__main__": unittest.main()
