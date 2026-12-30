package io.github.ccch1mneyyy.dsh_app.update

import android.content.pm.PackageInstaller
import org.junit.Assert.assertEquals
import org.junit.Test

class ApkInstallerStatusTest {
    @Test fun sessionStatusesMapToDartInstallStatusNames() {
        assertEquals("success", ApkInstaller.statusName(PackageInstaller.STATUS_SUCCESS, null))
        assertEquals("aborted", ApkInstaller.statusName(PackageInstaller.STATUS_FAILURE_ABORTED, null))
        assertEquals("blocked", ApkInstaller.statusName(PackageInstaller.STATUS_FAILURE_BLOCKED, null))
        assertEquals("conflict", ApkInstaller.statusName(PackageInstaller.STATUS_FAILURE_CONFLICT, null))
        assertEquals("incompatible", ApkInstaller.statusName(PackageInstaller.STATUS_FAILURE_INCOMPATIBLE, null))
        assertEquals("invalid", ApkInstaller.statusName(PackageInstaller.STATUS_FAILURE_INVALID, null))
        assertEquals("storage", ApkInstaller.statusName(PackageInstaller.STATUS_FAILURE_STORAGE, null))
        assertEquals("failure", ApkInstaller.statusName(PackageInstaller.STATUS_FAILURE, null))
    }

    @Test fun statusMessagesDisambiguateConflictAndIncompatible() {
        assertEquals(
            "signature",
            ApkInstaller.statusName(PackageInstaller.STATUS_FAILURE_CONFLICT, "INSTALL_FAILED_UPDATE_INCOMPATIBLE: package conflict"),
        )
        assertEquals("signature", ApkInstaller.statusName(PackageInstaller.STATUS_FAILURE, "Package signatures do not match"))
        assertEquals(
            "downgrade",
            ApkInstaller.statusName(PackageInstaller.STATUS_FAILURE_INCOMPATIBLE, "INSTALL_FAILED_VERSION_DOWNGRADE"),
        )
    }
}
