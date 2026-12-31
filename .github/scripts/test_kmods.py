import unittest
from datetime import datetime, timedelta, timezone

import kmods

NOW = datetime(2027, 1, 10, 12, tzinfo=timezone.utc)
EMPTY = {"version": 1, "drivers": {}, "retired": {}}


def describe(kernel="7.3.11", source="tag@1", recipe="r1", helpers="1"):
    return {"kernel": kernel, "recipe": recipe, "helpers": helpers, "source": [source],
            "rpms": [f"kmod-x-{kernel}", "x-common"]}


def publish(manifest, describes, now=NOW, build=True, salt="a"):
    p = kmods.plan(manifest, describes)
    built = {n: {f"kmod-{n}-{v['describe']['kernel']}-1-1.x86_64.rpm": salt * 64,
                 f"{n}-common-1-1.noarch.rpm": salt * 64}
             for n, v in p["drivers"].items() if build is True or n in build}
    return kmods.finalize(manifest, p, built, now)


class Describe(unittest.TestCase):
    def test_reads_a_description(self):
        d = kmods.parse_describe("recipe\tr\nhelpers\t1\nkernel\tk\nsource\tb\nsource\ta\nrpms\tx\n")
        self.assertEqual(d["source"], ["a", "b"])

    def test_refuses_what_it_cannot_read(self):
        for text in ("", "kernel\tk\n", "nonsense\tx\n", "kernel\n",
                     "recipe\tr\nhelpers\t1\nkernel\tk\nkernel\tl\nsource\ta\nrpms\tx\n"):
            with self.assertRaises(ValueError):
                kmods.parse_describe(text)


class Plan(unittest.TestCase):
    def setUp(self):
        self.manifest, _ = publish(EMPTY, {"a": describe(), "b": describe()})

    def why(self, d, **kw):
        return kmods.plan(self.manifest, {"a": d, "b": describe()}, **kw)["drivers"].get("a", {}).get("reasons")

    def test_nothing_changed_builds_nothing(self):
        self.assertEqual(kmods.plan(self.manifest, {"a": describe(), "b": describe()})["drivers"], {})

    def test_only_what_changed_is_built(self):
        p = kmods.plan(self.manifest, {"a": describe(source="tag@2"), "b": describe()})
        self.assertEqual(list(p["drivers"]), ["a"])

    def test_says_why(self):
        self.assertEqual(self.why(describe(source="tag@2")), ["source: tag@2"])
        self.assertEqual(self.why(describe(recipe="r2")), ["recipe changed"])
        self.assertEqual(self.why(describe(helpers="2")), ["build inputs changed"])
        self.assertEqual(self.why(describe(), forced=["a"]), ["forced"])

    def test_a_new_kernel_builds_everything(self):
        p = kmods.plan(self.manifest, {"a": describe("7.4"), "b": describe("7.4")})
        self.assertEqual(p["drivers"]["b"]["reasons"], ["new kernel: 7.3.11 → 7.4"])
        self.assertEqual(len(p["drivers"]), 2)

    def test_going_back_to_the_previous_kernel_builds_nothing(self):
        both, _ = publish(self.manifest, {"a": describe("7.4"), "b": describe("7.4")})
        self.assertEqual(kmods.plan(both, {"a": describe(), "b": describe()})["drivers"], {})

    def test_refuses_two_kernels_and_unknown_names(self):
        with self.assertRaises(ValueError):
            kmods.plan(EMPTY, {"a": describe("1"), "b": describe("2")})
        with self.assertRaises(ValueError):
            kmods.plan(EMPTY, {"a": describe()}, forced=["typo"])


    def test_a_driver_that_cannot_be_described_is_left_as_it_is(self):
        p = kmods.plan(self.manifest, {"b": describe("7.4")}, known=["a", "b"])
        self.assertEqual((list(p["drivers"]), p["undescribed"]), (["b"], ["a"]))
        self.assertIn("| a |", kmods.summary(p))
        new, _ = kmods.finalize(self.manifest, p, {}, NOW)
        self.assertEqual(new["drivers"]["a"], self.manifest["drivers"]["a"])


class Finalize(unittest.TestCase):
    def test_names_files_by_their_content(self):
        self.assertEqual(kmods.asset_name("a-8~rc1^2+b-1.fc45.x86_64.rpm", "0123456789"),
                         "a-8.rc1-2.b-1.fc45.x86_64.01234567.rpm")

    def test_keeps_two_kernels(self):
        m = EMPTY
        for kernel in ("1", "2", "3"):
            m, failed = publish(m, {"a": describe(kernel)}, salt=kernel)
        self.assertEqual([e["kernel"] for e in m["drivers"]["a"]], ["3", "2"])
        self.assertEqual(failed, [])
        self.assertEqual(set(m["retired"]), {"kmod-a-1-1-1.x86_64.11111111.rpm", "a-common-1-1.noarch.11111111.rpm"})

    def test_a_failed_driver_keeps_what_it_had_and_the_others_go_out(self):
        old, _ = publish(EMPTY, {"a": describe("1"), "b": describe("1")})
        new, failed = publish(old, {"a": describe("2"), "b": describe("2")}, build=["b"], salt="b")
        self.assertEqual(failed, ["a"])
        self.assertEqual(new["drivers"]["a"], old["drivers"]["a"])
        self.assertEqual([e["kernel"] for e in new["drivers"]["b"]], ["2", "1"])
        self.assertIn("a", kmods.plan(new, {"a": describe("2"), "b": describe("2")})["drivers"])

    def test_a_new_driver_that_fails_is_left_out(self):
        m, failed = publish(EMPTY, {"a": describe(), "b": describe()}, build=["b"])
        self.assertEqual((failed, list(m["drivers"])), (["a"], ["b"]))

    def test_a_removed_recipe_is_retired(self):
        old, _ = publish(EMPTY, {"a": describe(), "b": describe()})
        new, _ = publish(old, {"b": describe()})
        self.assertEqual(list(new["drivers"]), ["b"])
        self.assertEqual(len(new["retired"]), 2)

    def test_forgets_retired_files_after_a_day(self):
        old, _ = publish(EMPTY, {"a": describe(source="1")})
        new, _ = publish(old, {"a": describe(source="2")}, salt="b")
        later, _ = publish(new, {"a": describe(source="3")}, now=NOW + timedelta(days=2), salt="c")
        self.assertTrue(all("bbbbbbbb" in a for a in later["retired"]))


class Listed(unittest.TestCase):
    def test_lists_a_companion_once_and_both_kernels_modules(self):
        m, _ = publish(EMPTY, {"a": describe("1")})
        m, _ = publish(m, {"a": describe("2")}, salt="b")
        self.assertEqual(kmods.listed(m), ["a-common-1-1.noarch.bbbbbbbb.rpm", "kmod-a-1-1-1.x86_64.aaaaaaaa.rpm",
                                           "kmod-a-2-1-1.x86_64.bbbbbbbb.rpm"])


class Prune(unittest.TestCase):
    def test_waits_a_day_after_a_file_was_replaced(self):
        old, _ = publish(EMPTY, {"a": describe(source="1")}, now=NOW - timedelta(days=30))
        new, _ = publish(old, {"a": describe(source="2")}, salt="b")
        created = (NOW - timedelta(days=30)).isoformat().replace("+00:00", "Z")
        assets = [{"name": a, "created_at": created} for a in kmods.named(old) | kmods.named(new)]
        self.assertEqual(kmods.prune(new, assets, NOW + timedelta(hours=23)), [])
        self.assertEqual(kmods.prune(new, assets, NOW + timedelta(hours=25)), sorted(kmods.named(old)))

    def test_never_takes_what_is_listed_and_clears_leftovers(self):
        m, _ = publish(EMPTY, {"a": describe()})
        long_ago, just_now = "2026-01-01T00:00:00Z", "2027-01-10T11:00:00Z"
        assets = [{"name": a, "created_at": long_ago} for a in kmods.named(m)]
        assets += [{"name": "left.rpm", "created_at": long_ago}, {"name": "fresh.rpm", "created_at": just_now},
                   {"name": "notes.txt", "created_at": long_ago}]
        self.assertEqual(kmods.prune(m, assets, NOW), ["left.rpm"])


class Check(unittest.TestCase):
    def test_finds_missing_and_unexpected_packages(self):
        self.assertEqual(kmods.mismatch(["kmod-zfs-7", "libzfs[0-9]*"], ["kmod-zfs-7", "libzfs7"]), [])
        self.assertEqual(kmods.mismatch(["kmod-zfs-7", "libzfs[0-9]*"], ["kmod-zfs-7", "zfs-test"]),
                         ["missing: libzfs[0-9]*", "not described: zfs-test"])


if __name__ == "__main__":
    unittest.main()
