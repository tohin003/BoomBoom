package io.github.boomboom.ui

import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.Text
import androidx.compose.material3.TextField
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.assertTextEquals
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import io.github.boomboom.logic.AppServices
import io.github.boomboom.logic.UpdateDownload
import io.github.boomboom.logic.UpdateRelease
import io.github.boomboom.logic.UpdateSource
import io.github.boomboom.logic.UpdateStore
import io.github.boomboom.ui.browse.BrowseStart
import io.github.boomboom.ui.design.BoomTheme
import io.github.boomboom.ui.preview.PreviewMusicAPI
import io.github.boomboom.ui.update.UpdateQuestion
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.transformWhile
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.File
import java.io.IOException

/** The question about a newer version, and Settings' rows about it. */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = PHONE)
class UpdateTests : PlacesTest() {
    private class FakeSource : UpdateSource {
        var build: Int? = 4
        val steps = MutableStateFlow<UpdateDownload>(UpdateDownload.Downloading(0f))

        override suspend fun feed(): ByteArray = """
            {"android":{"version":"1.3","build":${build ?: throw IOException()},"date":"2026-12-24","size":24000000,
            "url":"https://github.com/someone/BoomBoom/releases/download/android-v1.3/BoomBoom.apk",
            "sha256":"${"a1".repeat(32)}","page":"https://getboomboom.vercel.app/#android",
            "notes":["Songs start sooner","The equaliser keeps its place"]}}
        """.trimIndent().toByteArray()

        override suspend fun kept(release: UpdateRelease): File? = null
        /** Ends with the file or the failure, as the real one does. */
        override fun download(release: UpdateRelease): Flow<UpdateDownload> = steps.transformWhile {
            emit(it)
            it is UpdateDownload.Downloading
        }
    }

    private val source = FakeSource()
    private val updates by lazy { UpdateStore(3, source, storage, storeScope, time = time) }
    private val file = File.createTempFile("BoomBoom", ".apk").apply { deleteOnExit() }
    private var mayInstall by mutableStateOf(true)
    private val pressed = ArrayList<String>()

    private fun showQuestion() {
        compose.setContent {
            BoomTheme { UpdateQuestion(updates, mayInstall, { pressed.add("install") }, { pressed.add("allow") }) }
        }
        updates.check()
        compose.waitForIdle()
    }

    private fun press(tag: String) {
        compose.onNodeWithTag(tag).performClick()
        compose.waitForIdle()
    }

    private fun step(step: UpdateDownload) {
        source.steps.value = step
        compose.waitForIdle()
    }

    private fun status(text: String) = compose.onNodeWithTag("update.status").assertTextEquals(text)

    @Test
    fun theQuestionSaysWhatIsNewAndHowBigItIs() {
        showQuestion()
        compose.onNodeWithText("BoomBoom 1.3 is here").assertIsDisplayed()
        compose.onNodeWithText("•  Songs start sooner").assertIsDisplayed()
        status("The download is 24 MB.")
        shot("update_question")
        press("update.later")
        compose.onNodeWithTag("update.question").assertDoesNotExist()
        assertFalse(updates.state.value.isAsking)
    }

    @Test
    fun aDownloadShowsItsProgressAndEndsAtTheInstaller() {
        showQuestion()
        press("update.download")
        step(UpdateDownload.Downloading(0.4f))
        status("Downloading 24 MB: 40%")
        compose.onNodeWithTag("update.progress").assertIsDisplayed()
        shot("update_downloading")
        step(UpdateDownload.Ready(file))
        press("update.install")
        // The listener may turn the installer down: the way back to it stays.
        compose.onNodeWithTag("update.install").assertIsDisplayed()
        assertEquals(listOf("install"), pressed)
    }

    @Test
    fun cancelGoesBackToTheQuestion() {
        showQuestion()
        press("update.download")
        press("update.cancel")
        status("The download is 24 MB.")
        compose.onNodeWithTag("update.download").assertIsDisplayed()
    }

    @Test
    fun aFailedDownloadSaysSoAndCanBeTriedAgain() {
        showQuestion()
        press("update.download")
        step(UpdateDownload.Failed(UpdateDownload.Reason.CONNECTION))
        status("The download broke off. Check your connection and try again.")
        source.steps.value = UpdateDownload.Downloading(0.1f)
        press("update.download")
        status("Downloading 24 MB: 10%")
    }

    @Test
    fun withoutAndroidsLeaveItSaysSoAndCarriesOnAfterwards() {
        mayInstall = false
        showQuestion()
        press("update.download")
        step(UpdateDownload.Ready(file))
        compose.onNodeWithText("Android first wants you to allow BoomBoom to install apps.", substring = true).assertIsDisplayed()
        shot("update_not_allowed")
        press("update.allow")
        mayInstall = true
        compose.waitForIdle()
        press("update.install")
        assertEquals(listOf("allow", "install"), pressed)
    }

    @Test
    fun theQuestionWaitsWhileTheListenerTypes() {
        val elsewhere = FocusRequester()
        compose.setContent {
            BoomTheme {
                Column {
                    TextField("", {}, Modifier.testTag("field"))
                    Text("Beside it", Modifier.focusRequester(elsewhere).focusable())
                }
                UpdateQuestion(updates, true, {}, {})
            }
        }
        compose.onNodeWithTag("field").performClick()
        compose.waitForIdle()
        updates.check()
        compose.mainClock.advanceTimeBy(5_000)
        compose.waitForIdle()
        compose.onNodeWithTag("update.question").assertDoesNotExist()
        compose.runOnIdle { elsewhere.requestFocus() }
        compose.mainClock.advanceTimeBy(1_000)
        compose.waitForIdle()
        compose.onNodeWithTag("update.question").assertIsDisplayed()
    }

    private fun showSettings() {
        val plain = build(cache = FakeCacheBackend())
        val services = AppServices(
            plain.api, plain.player, plain.equalizer, plain.session, plain.cache, plain.downloads, plain.listening, plain.playlists, updates,
        )
        showApp(services, BrowseStart.Settings)
        compose.onNodeWithTag("settings.list").performScrollToNode(hasTestTag("settings.checkForUpdates"))
    }

    @Test
    fun settingsAnswersACheckByHand() {
        source.build = 3
        showSettings()
        press("settings.checkForUpdates")
        compose.onNodeWithTag("settings.checkForUpdates").assertTextContains("You have the newest version")
        source.build = null
        press("settings.checkForUpdates")
        compose.onNodeWithTag("settings.checkForUpdates").assertTextContains("Could not check. Try again later.")
        compose.onNodeWithTag("settings.update").assertDoesNotExist()
    }

    @Test
    fun settingsKeepsTheUpdateAfterLaterAndDownloadsIt() {
        showSettings()
        updates.check()
        updates.later()
        compose.waitForIdle()
        val row = compose.onNodeWithTag("settings.update")
        row.assertTextContains("BoomBoom 1.3 is here")
        row.assertTextContains("24 MB")
        row.assertTextContains("Download")
        press("settings.update")
        step(UpdateDownload.Downloading(0.25f))
        row.assertTextContains("25%")
        shot("settings_update")
        step(UpdateDownload.Ready(file))
        row.assertTextContains("Install")
    }
}
