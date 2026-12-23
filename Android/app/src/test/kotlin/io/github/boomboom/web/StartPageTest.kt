package io.github.boomboom.web

import org.junit.Assert.assertEquals
import org.junit.Test

/** The page the hidden tab starts on. */
class StartPageTest {
    @Test
    fun aSignedInAccountStartsOnTheSongPlayedLast() {
        assertEquals("https://music.youtube.com/watch?v=dQw4w9WgXcQ", HiddenBrowser.startPage(true, "dQw4w9WgXcQ"))
    }

    @Test
    fun everyoneElseStartsOnTheHomePage() {
        assertEquals(HiddenBrowser.HOME, HiddenBrowser.startPage(false, "dQw4w9WgXcQ"))
        assertEquals(HiddenBrowser.HOME, HiddenBrowser.startPage(true, null))
        assertEquals(HiddenBrowser.HOME, HiddenBrowser.startPage(true, ""))
    }
}
