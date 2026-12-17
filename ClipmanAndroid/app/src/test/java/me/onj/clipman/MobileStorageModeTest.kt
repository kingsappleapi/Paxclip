package me.onj.clipman

import org.junit.Assert.assertEquals
import org.junit.Test

class MobileStorageModeTest {
    @Test
    fun legacyServerModeAndNullDefaultFallBackToLocal() {
        assertEquals(MobileStorageMode.Local, MobileStorageMode.fromStoredValue(null))
        assertEquals(MobileStorageMode.Local, MobileStorageMode.fromStoredValue(""))
        assertEquals(MobileStorageMode.Local, MobileStorageMode.fromStoredValue("server"))
        assertEquals(MobileStorageMode.Local, MobileStorageMode.fromStoredValue("Server"))
        assertEquals(MobileStorageMode.Local, MobileStorageMode.fromStoredValue("local"))
        assertEquals(MobileStorageMode.SharedFolder, MobileStorageMode.fromStoredValue("sharedFolder"))
    }
}
