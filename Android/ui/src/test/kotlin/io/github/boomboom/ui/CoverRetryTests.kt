package io.github.boomboom.ui

import android.graphics.Bitmap
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.unit.dp
import coil3.ImageLoader
import coil3.SingletonImageLoader
import coil3.annotation.DelicateCoilApi
import coil3.asImage
import coil3.decode.DataSource
import coil3.intercept.Interceptor
import coil3.request.ErrorResult
import coil3.request.SuccessResult
import io.github.boomboom.models.Artwork
import io.github.boomboom.models.Thumbnail
import io.github.boomboom.ui.design.ArtworkView
import io.github.boomboom.ui.design.BoomTheme
import io.github.boomboom.ui.design.LocalNetworkReturns
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.IOException

/** A cover that could not be fetched without a network comes by itself when the connection is back. */
@OptIn(DelicateCoilApi::class)
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = PHONE)
class CoverRetryTests : ScreenTest() {
    @After
    fun forgetLoader() = SingletonImageLoader.reset()

    @Test
    fun aMissingCoverIsAskedForAgainWhenTheConnectionReturnsAndALoadedOneIsNot() {
        var isOnline = false
        var asked = 0
        val service = Interceptor { chain ->
            asked += 1
            if (isOnline) {
                SuccessResult(Bitmap.createBitmap(8, 8, Bitmap.Config.ARGB_8888).asImage(), chain.request, DataSource.NETWORK)
            } else {
                ErrorResult(null, chain.request, IOException("no network"))
            }
        }
        SingletonImageLoader.setUnsafe(ImageLoader.Builder(RuntimeEnvironment.getApplication()).components { add(service) }.build())
        var returns by mutableIntStateOf(0)
        val cover = Artwork(listOf(Thumbnail("https://covers.example/one=w544-h544", 544, 544)))
        compose.setContent {
            CompositionLocalProvider(LocalNetworkReturns provides returns) { BoomTheme { ArtworkView(cover, 200.dp) } }
        }
        compose.waitUntil(5_000) { asked == 1 }

        isOnline = true
        compose.runOnUiThread { returns = 1 }
        repeat(20) {
            compose.mainClock.advanceTimeBy(200)
            compose.waitForIdle()
        }
        assertEquals("asked again", 2, asked)

        compose.runOnUiThread { returns = 2 }
        compose.mainClock.advanceTimeBy(5_000)
        compose.waitForIdle()
        assertEquals(2, asked)
    }
}
