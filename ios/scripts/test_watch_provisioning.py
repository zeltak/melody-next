# SPDX-License-Identifier: GPL-3.0-only
import datetime
import unittest
from watch_provisioning import validate_profile


class WatchProvisioningTests(unittest.TestCase):
    def setUp(self):
        self.now = datetime.datetime(2026, 11, 12)
        self.expiry = self.now + datetime.timedelta(days=7)

    def test_phone_only_profile_cannot_be_used_as_watch_install_evidence(self):
        profile = {"ProvisionedDevices": ["phone"], "ExpirationDate": self.expiry}
        with self.assertRaisesRegex(ValueError, "does not include this Watch"):
            validate_profile(profile, "watch", self.now)

    def test_watch_registration_and_unexpired_profile_are_both_required(self):
        profile = {"ProvisionedDevices": ["phone", "watch"], "ExpirationDate": self.expiry}
        validate_profile(profile, "watch", self.now)
        profile["ExpirationDate"] = self.now
        with self.assertRaisesRegex(ValueError, "expired"):
            validate_profile(profile, "watch", self.now)

    def test_missing_device_registration_and_missing_expiration_fail_closed(self):
        with self.assertRaises(ValueError):
            validate_profile({}, "watch", self.now)
        with self.assertRaises(ValueError):
            validate_profile({"ProvisionedDevices": ["watch"]}, "watch", self.now)


if __name__ == "__main__":
    unittest.main()
