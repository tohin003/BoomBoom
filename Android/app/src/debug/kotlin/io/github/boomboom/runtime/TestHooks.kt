package io.github.boomboom.runtime

import android.content.Intent
import io.github.boomboom.logic.UpdateAddresses
import java.net.URI

/**
 * The command-line test hooks (see [Diagnostics]), in debug builds. The release build has an empty stand-in of the
 * same name: the app's window can be opened by any app on the phone, and nothing in a released app may let one of
 * them play, seek or run script in the tab the listener is signed in to.
 */
object TestHooks {
    val updateAddresses: UpdateAddresses get() = TestAddresses

    fun take(intent: Intent?, runtime: BoomRuntime) = Diagnostics.take(intent, runtime)
}

/** The app's own addresses, and besides them the computer the emulator runs on. */
internal object TestAddresses : UpdateAddresses() {
    /** Another place for the releases list, for as long as the process lives. */
    var testFeed: String? = null

    override val feed: String get() = testFeed ?: super.feed
    override fun allows(uri: URI): Boolean = super.allows(uri) || uri.host == "10.0.2.2"
}
