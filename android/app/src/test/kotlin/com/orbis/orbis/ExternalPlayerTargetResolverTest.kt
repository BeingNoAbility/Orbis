package com.orbis.orbis

import android.content.ActivityNotFoundException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ExternalPlayerTargetResolverTest {

    @Test
    fun nullOrBlankPreferredPackageReturnsNullForChooser() {
        assertNull(
            ExternalPlayerTargetResolver.resolveTarget(
                preferredPackage = null,
                preferredActivity = "com.example.PlayerActivity",
                mimeType = "video/x-matroska",
                isComponentResolvable = { _, _ -> true },
            ),
        )
        assertNull(
            ExternalPlayerTargetResolver.resolveTarget(
                preferredPackage = "   ",
                preferredActivity = null,
                mimeType = "audio/flac",
                isComponentResolvable = { _, _ -> true },
            ),
        )
    }

    @Test
    fun vlcVideoPrefersExplicitVideoPlayerActivityToPreserveActivityResult() {
        val target = ExternalPlayerTargetResolver.resolveTarget(
            preferredPackage = ExternalPlayerTargetResolver.VLC_RELEASE_PACKAGE,
            preferredActivity = "org.videolan.vlc.StartActivity",
            mimeType = "video/mp4",
            isComponentResolvable = { pkg, act ->
                pkg == ExternalPlayerTargetResolver.VLC_RELEASE_PACKAGE &&
                    act == ExternalPlayerTargetResolver.VLC_VIDEO_PLAYER_ACTIVITY
            },
        )
        assertEquals(ExternalPlayerTargetResolver.VLC_RELEASE_PACKAGE, target?.packageName)
        assertEquals(ExternalPlayerTargetResolver.VLC_VIDEO_PLAYER_ACTIVITY, target?.activityName)
    }

    @Test
    fun vlcAudioDoesNotForceVideoPlayerActivity() {
        val target = ExternalPlayerTargetResolver.resolveTarget(
            preferredPackage = ExternalPlayerTargetResolver.VLC_DEBUG_PACKAGE,
            preferredActivity = "org.videolan.vlc.StartActivity",
            mimeType = "audio/flac",
            isComponentResolvable = { _, act -> act == "org.videolan.vlc.StartActivity" },
        )
        assertEquals(ExternalPlayerTargetResolver.VLC_DEBUG_PACKAGE, target?.packageName)
        assertEquals("org.videolan.vlc.StartActivity", target?.activityName)
    }

    @Test
    fun mxAndMpvKtAndNovaUseExplicitActivityWhenResolvableAndFallbackToPackageOtherwise() {
        val mx = ExternalPlayerTargetResolver.resolveTarget(
            preferredPackage = "com.mxtech.videoplayer.ad",
            preferredActivity = "com.mxtech.videoplayer.ad.ActivityScreen",
            mimeType = "video/x-matroska",
            isComponentResolvable = { _, _ -> true },
        )
        assertEquals("com.mxtech.videoplayer.ad", mx?.packageName)
        assertEquals("com.mxtech.videoplayer.ad.ActivityScreen", mx?.activityName)

        val mpvKtFallback = ExternalPlayerTargetResolver.resolveTarget(
            preferredPackage = "live.mehiz.mpvkt",
            preferredActivity = "live.mehiz.mpvkt.NonExistentActivity",
            mimeType = "video/mp4",
            isComponentResolvable = { _, _ -> false },
        )
        assertEquals("live.mehiz.mpvkt", mpvKtFallback?.packageName)
        assertNull(mpvKtFallback?.activityName)

        val nova = ExternalPlayerTargetResolver.resolveTarget(
            preferredPackage = "org.courville.nova",
            preferredActivity = "com.archos.mediacenter.video.player.PlayerActivity",
            mimeType = "video/webm",
            isComponentResolvable = { _, _ -> true },
        )
        assertEquals("org.courville.nova", nova?.packageName)
        assertEquals("com.archos.mediacenter.video.player.PlayerActivity", nova?.activityName)
    }

    @Test
    fun uninstalledOrForbiddenPlayerFallsBackToSystemChooserAndFlagsFallback() {
        var chooserInvoked = false
        val outcomeNotFound = ExternalPlayerTargetResolver.launchWithChooserFallback(
            target = ExternalPlayerTarget("com.removed.player", "com.removed.PlayerActivity"),
            launchDirect = { throw ActivityNotFoundException("package uninstalled") },
            clearTargetAndLaunchChooser = { chooserInvoked = true },
        )
        assertTrue(chooserInvoked)
        assertTrue(outcomeNotFound.launched)
        assertTrue(outcomeNotFound.fallbackToChooser)

        var securityChooserInvoked = false
        val outcomeSecurity = ExternalPlayerTargetResolver.launchWithChooserFallback(
            target = ExternalPlayerTarget("com.private.player", "com.private.NonExported"),
            launchDirect = { throw SecurityException("activity not exported") },
            clearTargetAndLaunchChooser = { securityChooserInvoked = true },
        )
        assertTrue(securityChooserInvoked)
        assertTrue(outcomeSecurity.launched)
        assertTrue(outcomeSecurity.fallbackToChooser)
    }

    @Test
    fun directLaunchSuccessSetsFallbackToChooserFalse() {
        var directCalled = false
        var chooserCalled = false
        val outcome = ExternalPlayerTargetResolver.launchWithChooserFallback(
            target = ExternalPlayerTarget("org.videolan.vlc", ExternalPlayerTargetResolver.VLC_VIDEO_PLAYER_ACTIVITY),
            launchDirect = { directCalled = true },
            clearTargetAndLaunchChooser = { chooserCalled = true },
        )
        assertTrue(directCalled)
        assertFalse(chooserCalled)
        assertTrue(outcome.launched)
        assertFalse(outcome.fallbackToChooser)
    }

    @Test
    fun dedupeAndSortPlayersExcludesSelfPrefersVlcVideoActivityAndSortsByLabel() {
        val result = ExternalPlayerTargetResolver.dedupeAndSortPlayers(
            candidates = listOf(
                ExternalPlayerCandidate("com.orbis.orbis", "com.orbis.orbis.MainActivity", "Orbis"),
                ExternalPlayerCandidate("org.videolan.vlc", "org.videolan.vlc.StartActivity", "VLC"),
                ExternalPlayerCandidate(
                    "org.videolan.vlc",
                    ExternalPlayerTargetResolver.VLC_VIDEO_PLAYER_ACTIVITY,
                    "VLC",
                ),
                ExternalPlayerCandidate("com.mxtech.videoplayer.ad", "com.mxtech.ActivityScreen", "MX Player"),
                ExternalPlayerCandidate("live.mehiz.mpvkt", "live.mehiz.mpvkt.PlayerActivity", "mpvKt"),
            ),
            ownPackageName = "com.orbis.orbis",
            isVideoQuery = true,
        )
        assertEquals(listOf("mpvKt", "MX Player", "VLC"), result.map { it.label })
        assertEquals(
            ExternalPlayerTargetResolver.VLC_VIDEO_PLAYER_ACTIVITY,
            result.first { it.packageName == "org.videolan.vlc" }.activityName,
        )
    }

    @Test
    fun supersededLaunchPreservesFallbackToChooserAndIgnoresLateStaleActivityResult() {
        val tracker = PendingExternalPlayTracker<String>()
        val delivered = mutableListOf<Pair<String, Map<String, Any?>>>()
        var req1 = -1
        var req2 = -1

        // Launch 1 falls back to system chooser (e.g. saved player uninstalled).
        tracker.beginLaunch(
            callback = "cb-1",
            deliver = { cb, payload -> delivered.add(cb to payload) },
        ) { reqCode ->
            req1 = reqCode
            ExternalPlayerLaunchOutcome(launched = true, fallbackToChooser = true)
        }
        assertTrue(delivered.isEmpty())
        assertTrue(tracker.hasActiveRequest(req1))

        // Launch 2 supersedes Launch 1 before Activity 1 finishes.
        tracker.beginLaunch(
            callback = "cb-2",
            deliver = { cb, payload -> delivered.add(cb to payload) },
        ) { reqCode ->
            req2 = reqCode
            ExternalPlayerLaunchOutcome(launched = true, fallbackToChooser = false)
        }
        assertTrue(req1 != req2)
        assertEquals(1, delivered.size)
        assertEquals("cb-1", delivered[0].first)
        assertEquals(mapOf("launched" to true, "fallbackToChooser" to true), delivered[0].second)

        // Late onActivityResult from superseded Launch 1 must NOT resolve or corrupt Launch 2.
        assertFalse(tracker.hasActiveRequest(req1))
        val consumedStale = tracker.completeActivityResult(
            requestCode = req1,
            positionMs = 99_000L,
            durationMs = 200_000L,
            endBy = "user",
        ) { cb, payload -> delivered.add(cb to payload) }
        assertFalse(consumedStale)
        assertEquals(1, delivered.size)
        assertTrue(tracker.hasActiveRequest(req2))

        // Launch 2 finishes normally and delivers its own progress with fallbackToChooser=false.
        val consumedActive = tracker.completeActivityResult(
            requestCode = req2,
            positionMs = 450_000L,
            durationMs = 900_000L,
            endBy = "user",
        ) { cb, payload -> delivered.add(cb to payload) }
        assertTrue(consumedActive)
        assertEquals(2, delivered.size)
        assertEquals("cb-2", delivered[1].first)
        assertEquals(
            mapOf<String, Any?>(
                "launched" to true,
                "fallbackToChooser" to false,
                "positionMs" to 450_000L,
                "durationMs" to 900_000L,
                "endBy" to "user",
            ),
            delivered[1].second,
        )
        assertFalse(tracker.hasActiveRequest(req2))
    }

    @Test
    fun supersededLaunchFailureAndExceptionStillPreservePriorFallbackAndClearSlot() {
        val tracker = PendingExternalPlayTracker<String>()
        val delivered = mutableListOf<Pair<String, Map<String, Any?>>>()

        // Launch 1 active with fallbackToChooser=true.
        tracker.beginLaunch(
            callback = "cb-1",
            deliver = { cb, payload -> delivered.add(cb to payload) },
        ) { ExternalPlayerLaunchOutcome(launched = true, fallbackToChooser = true) }

        // Launch 2 fails to launch even after chooser fallback.
        var req2 = -1
        tracker.beginLaunch(
            callback = "cb-2",
            deliver = { cb, payload -> delivered.add(cb to payload) },
        ) { reqCode ->
            req2 = reqCode
            ExternalPlayerLaunchOutcome(launched = false, fallbackToChooser = true)
        }
        assertEquals(2, delivered.size)
        assertEquals("cb-1" to mapOf<String, Any?>("launched" to true, "fallbackToChooser" to true), delivered[0])
        assertEquals("cb-2" to mapOf<String, Any?>("launched" to false, "fallbackToChooser" to true), delivered[1])
        assertFalse(tracker.hasActiveRequest(req2))

        // Launch 3 throws an unexpected exception -> slot cleared and launched=false delivered.
        var req3 = -1
        tracker.beginLaunch(
            callback = "cb-3",
            deliver = { cb, payload -> delivered.add(cb to payload) },
        ) { reqCode ->
            req3 = reqCode
            throw IllegalStateException("activity start failed")
        }
        assertEquals(3, delivered.size)
        assertEquals("cb-3" to mapOf<String, Any?>("launched" to false, "fallbackToChooser" to false), delivered[2])
        assertFalse(tracker.hasActiveRequest(req3))
    }

    @Test
    fun flushStalePreservesFallbackOnDestroySwallowsDeliveryErrorsAndWrapsRequestCodes() {
        val tracker = PendingExternalPlayTracker<String>(minRequestCode = 4200, maxRequestCode = 4201)
        val delivered = mutableListOf<Pair<String, Map<String, Any?>>>()
        val allocated = mutableListOf<Int>()

        tracker.beginLaunch(
            callback = "cb-destroy",
            deliver = { cb, payload -> delivered.add(cb to payload) },
        ) { req ->
            allocated.add(req)
            ExternalPlayerLaunchOutcome(launched = true, fallbackToChooser = true)
        }

        // Simulate onDestroy with detached engine throwing during flush -> state must still clear.
        var threw = false
        tracker.flushStale { _, payload ->
            assertEquals(true, payload["fallbackToChooser"])
            threw = true
            throw IllegalStateException("detached FlutterEngine")
        }
        assertTrue(threw)
        assertFalse(tracker.hasActiveRequest(4200))

        // Second flush is a no-op.
        tracker.flushStale { cb, payload -> delivered.add(cb to payload) }
        assertTrue(delivered.isEmpty())

        // Verify request code wraps cleanly across min..max range.
        tracker.beginLaunch(
            callback = "cb-wrap-1",
            deliver = { cb, payload -> delivered.add(cb to payload) },
        ) { req ->
            allocated.add(req)
            ExternalPlayerLaunchOutcome(launched = false, fallbackToChooser = false)
        }
        tracker.beginLaunch(
            callback = "cb-wrap-2",
            deliver = { cb, payload -> delivered.add(cb to payload) },
        ) { req ->
            allocated.add(req)
            ExternalPlayerLaunchOutcome(launched = false, fallbackToChooser = false)
        }
        assertEquals(listOf(4200, 4201, 4200), allocated)
    }
}
