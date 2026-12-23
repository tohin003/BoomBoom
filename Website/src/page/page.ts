import { BANDS, MOST, PRESETS } from '../sound/settings.ts';
import { ANCHORS, barOffer, film, firstLook, type Found, heroOffer, mark, NAMES, offer, shot, SOURCE } from './parts.ts';
import { pictures } from './pictures.ts';
import { PLATFORMS, type Platform, type Releases } from './releases.ts';

const INSTALL_LINE = 'bash -c "$(curl -fsSL https://getboomboom.vercel.app/iphone.sh)"';
const hertz = (band: number) => band < 1000 ? `${band}` : `${band / 1000}k`;

const bar = (releases: Releases) => `<header class="bar"><nav aria-label="On this page"><a class="bar-mark" href="#top" aria-label="BoomBoom, to the top">${mark()}</a><a href="#sound">Sound</a><a href="#iphone">iPhone</a><a href="#help">Help</a><button class="bar-pause" type="button" data-play aria-label="Pause the loop">${mark()}</button><span data-bar-offer>${barOffer(null, releases)}</span></nav></header>`;

/** A Mac window and an iPhone, each in the one frame it has everywhere on the page. */
const onMac = (inside: string, kind = '') => inside && `<div class="window${kind}">${inside}</div>`;
const onPhone = (inside: string) => inside && `<div class="handset">${inside}</div>`;
const WINDOW = '(max-width: 700px) 92vw, 1080px', PHONE = '(max-width: 700px) 60vw, 270px';

const hero = (releases: Releases, found: Found) => `<section class="hero" id="top"><h1>Music should go <em>boom.</em></h1><p class="second">A free music player with a sound engine of its own.</p><div class="hero-offer" data-hero-offer>${heroOffer(null, releases)}</div>
<div class="duo"><i class="glow" aria-hidden="true"></i>${onMac(shot(found, 'mac-home', 'BoomBoom on a Mac: Home, with top picks and recently played songs', WINDOW, true))}${onPhone(shot(found, 'iphone-player', 'BoomBoom on an iPhone: a song is playing, over its cover’s own colours', '(max-width: 700px) 30vw, 270px', true))}</div></section>`;

/** The app, state by state: one place on the screen while the page scrolls by (look/tour.ts), one under the other without that. A small screen sees the phone. */
const tour = (found: Found) => {
  const player = shot(found, 'mac-nowplaying', '', WINDOW), both = (mac: string, phone: string) => `<div class="for-wide">${mac}</div><div class="for-small">${phone}</div>`;
  const states = [
    ['Everything you play, up front.', 'Top picks, recent songs and your playlists share one page.', both(onMac(film(found, 'mac-tour', 'A walk through the Mac app', WINDOW) || shot(found, 'mac-home', 'Home on the Mac', WINDOW)), onPhone(shot(found, 'iphone-home', 'Home on the iPhone', PHONE)))],
    ['The next song is no secret.', 'The queue sits right beside the song. Drag it into the order you want.', both(onMac(shot(found, 'mac-nowplaying', 'The player on the Mac: a large cover, and the queue beside it', WINDOW)), onPhone(shot(found, 'iphone-player', 'The player on the iPhone', PHONE)))],
    ['An equaliser you can grab.', 'Pull a dot up for more, down for less, sideways to move it. Your ears do the rest.', both(onMac(player) + onMac(shot(found, 'mac-equaliser', 'The equaliser on the Mac: a curve with dots to drag', '640px'), ' is-front'), onPhone(shot(found, 'iphone-equaliser', 'The equaliser on the iPhone', PHONE)))],
    ['It fits in a pocket, too.', 'The iPhone app runs the same sound engine as the Mac.', both(onMac(player), '') + onPhone(film(found, 'iphone-tour', 'A walk through the iPhone app', PHONE) || shot(found, 'iphone-library', 'A playlist on the iPhone', PHONE))],
  ];
  return `<section class="tour" id="app" data-tour><div class="pin">${states.map(([title, text, picture], i) => `<article class="state${i ? '' : ' is-on'}" data-state-of-app><div class="state-text"><h2>${title}</h2><p class="second">${text}</p></div><div class="state-picture">${picture}</div></article>`).join('')}</div></section>`;
};

const head = (title: string, text: string) => `<div class="head"><h2>${title}</h2><p class="second">${text}</p></div>`;
/** The word does what it says: its letters move apart with the slider. */
const spread = (word: string) => `<span class="spread" aria-hidden="true">${[...word].map(letter => `<span>${letter}</span>`).join('')}</span>`;
const sound = `<section class="sound" id="sound">${head('Turn it up. We mean it.', 'This is the app’s own sound engine, running in your browser. Press play and pull it about.')}
<noscript><p class="no-script">The things to play with need JavaScript. The downloads do not.</p></noscript>
<div class="instrument">
<div class="instrument-top"><button class="play" type="button" data-play aria-label="Play the loop">${mark()}</button><div><p class="song">The loop</p><p class="note" role="status" data-status>Thirty seconds, ours, made in your browser.</p></div><button class="compare" type="button" data-compare aria-pressed="false">Hold to compare</button></div>
<div class="eq" data-eq><canvas data-eq-canvas aria-hidden="true"></canvas>
<div class="handles" role="group" aria-label="Equaliser">${BANDS.map(Math.floor).map((band, i) => `<div class="column"><div class="handle" role="slider" tabindex="0" aria-orientation="vertical" aria-label="${band < 1000 ? `${band} hertz` : `${band / 1000} kilohertz`}" aria-valuemin="${-MOST}" aria-valuemax="${MOST}" aria-valuenow="0" aria-valuetext="0 decibels" data-band="${i}"></div></div>`).join('')}</div>
<div class="scale" aria-hidden="true">${BANDS.map(Math.floor).map(band => `<span>${hertz(band)}</span>`).join('')}</div></div>
<div class="presets" role="group" aria-label="Equaliser presets">${PRESETS.map(([name], i) => `<button type="button" data-preset="${i}" aria-pressed="${i === 0}">${name}</button>`).join('')}</div>
<div class="knobs">
<div><h3>Equaliser</h3><p>Ten bands, from the rumble to the shimmer. Drag a dot, or swipe across them all.</p></div>
<div><h3 data-width-word>${spread('Width')}<label class="unseen" for="width">Width</label> <output for="width" data-width-value>as recorded</output></h3><input id="width" type="range" min="0" max="2" step="0.05" value="1" data-width><p>Left is one speaker, right is a wide room. The middle is what the artist made.</p></div>
<div><h3><label for="volume">Volume</label> <output for="volume" data-volume-value>100 %</output></h3><input id="volume" type="range" min="0" max="1" step="0.01" value="1" data-volume><p>Just volume. Not everything is clever.</p></div>
</div></div></section>`;

/** From above: two speakers, two ears, four ways. Off and on differ in site.css, the song moves it (look/apart.ts). */
const blob = (name: string) => `<ellipse class="blob is-${name}" cx="400" cy="112" rx="150" ry="104" fill="url(#blob-${name})"/>`;
const grille = (x: number) => `<path class="grille" d="${[0, 9, 18].map(dx => `M${x + dx} 226v104`).join('')}"/>`;
const apart = `<section class="apart" id="apart">${head('Two speakers. Finally apart.', 'In a laptop they sit so close that both ears hear both. BoomBoom takes away what reaches the wrong ear.')}
<div class="apart-drawing" data-apart-drawing><svg viewBox="0 0 800 620" aria-hidden="true"><defs>${['left', 'middle', 'right'].map(name => `<radialGradient id="blob-${name}"><stop offset="0"/><stop offset=".45"/><stop offset="1"/></radialGradient>`).join('')}</defs>
${blob('left')}${blob('right')}${blob('middle')}
<rect class="laptop-screen" x="216" y="184" width="368" height="12" rx="6"/><rect class="laptop" x="216" y="200" width="368" height="224" rx="16"/><rect class="keys" x="272" y="222" width="256" height="112" rx="8"/><path class="key-rows" d="M272 250h256M272 278h256M272 306h256"/><rect class="pad" x="342" y="348" width="116" height="62" rx="8"/>${grille(235)}${grille(547)}
<path class="way is-left is-crossing" d="M244 338C300 440 440 440 459 535"/><path class="way is-right is-crossing" d="M556 338C500 440 360 440 341 535"/><path class="way is-left" d="M244 338C246 430 290 500 345 541"/><path class="way is-right" d="M556 338C554 430 510 500 455 541"/>
<path class="head-top" d="M391 499l9-15 9 15z"/><rect class="head-top" x="345" y="530" width="14" height="30" rx="7"/><rect class="head-top" x="441" y="530" width="14" height="30" rx="7"/><ellipse class="head-top" cx="400" cy="548" rx="47" ry="54"/></svg></div>
<p class="unseen" role="status" data-apart-words></p>
<div class="apart-controls"><button class="play" type="button" data-play aria-label="Play the loop">${mark()}</button><span id="separation">Speaker separation</span><button class="switch" type="button" role="switch" aria-checked="false" aria-labelledby="separation" data-separation><i></i></button></div>
<dl class="apart-numbers"><div class="is-without"><dt>Without</dt><dd>2 to 4 dB</dd></div><div class="is-with"><dt>With</dt><dd>7 to 16 dB</dd></div></dl>
<p class="apart-what">How much louder a sound on the left is at the left ear. The middle, where the singer is, stays as it is.</p>
<p class="apart-note">For the speakers built into your device. In the app it rests on headphones. Here, take them off to hear it. On a phone, hold it sideways.</p></section>`;

const menuBar = '<div class="menu-bar" aria-hidden="true"><span><b>BoomBoom</b>File</span><span>Edit</span><span>Controls</span><span class="clock">Wed 23 Dec 19:00</span></div>';
const cover = (index: number, name: string) => `<button type="button" class="cover cover-${index}" data-cover="${index}" aria-pressed="${index === 0}" aria-label="${name}"><i class="cover-art"></i></button>`;

/** The top of a MacBook. A click on the notch lets a small player out: it plays the loop (look/notch.ts). */
const notch = (found: Found) => `<section class="notch-section is-dark" id="notch">${head('Your notch has a <em>job.</em>', 'While a song plays, it glows in the colours of the cover and moves with the beat.')}
<div class="macbook"><div class="lid" data-lid><canvas class="mac-light" data-mac-light aria-hidden="true"></canvas>${menuBar}
<div class="island" data-island><button type="button" class="mac-notch" data-notch aria-expanded="false" aria-controls="island" aria-label="The notch: open the small player"></button>
<div class="island-inside" id="island" data-island-inside inert><div class="island-song"><i class="cover-art" data-island-cover></i><p><strong>The loop</strong><span>BoomBoom, 128 bpm</span></p><div class="live" aria-hidden="true">${'<i></i>'.repeat(8)}</div></div>
<div class="island-place"><span data-island-now>0:00</span><input type="range" min="0" max="30" step="0.1" value="0" aria-label="Place in the loop" data-island-place><span>0:30</span></div>
<div class="island-buttons"><button type="button" data-island-start aria-label="Back to the start"><svg viewBox="0 0 24 24"><path d="M20 5v14l-9-7zM10.500 5v14l-9-7z"/></svg></button><button type="button" class="island-play" data-play aria-label="Play the loop"><svg viewBox="0 0 24 24"><path class="is-play" d="M7 4v16l13-8z"/><path class="is-pause" d="M8 5v14M16 5v14"/></svg></button><label><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M3 9v6h4l5 4V5L7 9z"/><path class="waves" d="M15.500 9a4 4 0 0 1 0 6M18 6.500a8 8 0 0 1 0 11"/></svg><input type="range" min="0" max="1" step="0.01" value="1" aria-label="Volume" data-island-volume></label></div>
<p class="island-next">Next: The loop. It is a loop.</p></div></div>
<p class="hint"><span>Press play. It needs something to listen to.</span><span>There it goes. Press the notch.</span></p></div></div>
<div class="covers"><button class="play" type="button" data-play aria-label="Play the loop">${mark()}</button><div class="cover-row" role="group" aria-label="The cover gives the light its colours">${cover(0, 'House yellow')}${cover(1, 'Sunset')}${cover(2, 'Late night')}${cover(3, 'Mint')}</div>
<div class="no-notch"><span id="no-notch">No notch? It works without</span><button class="switch" type="button" role="switch" aria-checked="false" aria-labelledby="no-notch" data-no-notch><i></i></button></div></div>
${found.films.has('notch-light') ? `<figure class="real">${film(found, 'notch-light', 'The light around the notch of a real Mac, moving with a song', '(max-width: 700px) 190vw, 832px')}<figcaption>And this is the real one, recorded on a Mac.</figcaption></figure>` : ''}</section>`;

/** The app itself, on a drawn screen of its system. The frame comes when somebody is near (look/stage.ts). */
const stage = (releases: Releases, found: Found) => !found.hasReplica ? '' : `<section class="try is-dark" id="try">${head('Take a closer look.', 'This is the app, not a picture of it. Press anything.')}
<div class="stage-bar"><div class="systems" role="group" aria-label="Show the app for">${(['mac', 'windows', 'ios', 'android'] as const).map(platform => `<button type="button" data-as="${ANCHORS[platform]}" aria-pressed="${platform === 'mac'}">${NAMES[platform]}</button>`).join('')}</div><button class="button" type="button" data-full>Full screen</button></div>
<div class="stage" data-stage="mac"><p class="first-look" data-first-look>${firstLook(releases)}</p><canvas class="mac-light" data-stage-light aria-hidden="true"></canvas><div class="mac-notch" aria-hidden="true"></div>${menuBar}
<div class="stage-app" data-stage-app><div class="stage-wait" data-stage-wait>${(['mac', 'windows', 'iphone', 'android'] as const).map(as => `<div data-wait="${as}">${shot(found, `${as}-home`, '', as === 'mac' || as === 'windows' ? '90vw' : '24rem') || `<i class="app-icon">${mark()}</i>`}</div>`).join('')}</div></div>
<div class="task-bar" aria-hidden="true"><i></i><span class="app-icon">${mark()}</span><i></i><i></i><b>19:00<br>23/12/2026</b></div></div>
<dialog class="full" data-full-dialog aria-label="BoomBoom, over the whole page"><div data-full-app></div><button type="button" class="full-close" data-full-close>Close</button></dialog></section>`;

/** Six small drawings that show what the words say. Each moves once when it comes on the screen and ends as it is drawn here (site.css). */
const row = (cover: number, name: string) => `<li><i class="cover-art art-${cover}"></i>${name}</li>`;
const ARROW = '<path d="M50 28v40M33 52l17 17 17-17"/>';
const TILES: [name: string, drawing: string, title: string, text: string][] = [
  ['lyrics', '<div><p>They said to turn it down</p><p>so we turned it up</p><p>and the kettle joined in</p><p>on drums</p></div>', 'Lyrics that keep up', 'Line by line, on songs that have them. Singing is optional.'],
  ['kept', `<svg viewBox="0 0 100 100"><circle class="full-disc" cx="50" cy="50" r="46"/><circle class="track" cx="50" cy="50" r="46"/><circle class="way" cx="50" cy="50" r="46" pathLength="100"/>${ARROW}</svg>`, 'Downloads', 'For planes, tunnels and other places without signal.'],
  ['top', `<ol><li>1</li><li>2</li><li>3</li></ol><ul>${row(2, 'That one again')}${row(1, 'The one from summer')}${row(3, 'Just this once')}</ul>`, 'My Top 100', 'Sign in, and every device you use keeps the same list of what you play most.'],
  ['sleep', '<p>0:03</p><p>0:02</p><p>0:01</p><p>zzz</p>', 'A sleep timer', 'It stays up so you don’t have to.'],
  ['accounts', '<b></b><p>You</p><p>Gym</p><p>Sad</p>', 'Three accounts', 'Gym you and sad you, kept apart.'],
  ['update', '<div><h4>BoomBoom 1.2 is here</h4><p>• A few things got better</p><p>• Nothing got worse</p><p><span>Later</span><span>Download</span></p></div>', 'Always current', 'The Mac, iPhone and Android apps tell you when there is a new version.'],
];
const rest = `<section class="rest" id="more">${head('And the rest of it.', 'Small things you would miss.')}<ul class="tiles">${TILES.map(([name, drawing, title, text]) => `<li class="tile" data-tile><div class="drawing is-${name}" aria-hidden="true">${drawing}</div><h3>${title}</h3><p>${text}</p></li>`).join('')}</ul></section>`;

/** Only what the engine's source, its tests or the release file say. The distortion figures come when they are measured again. */
const SPECS = [
  ['Sound', '48 kHz, 64-bit arithmetic, no resampling'], ['Equaliser', 'Ten bands, 31 Hz to 16 kHz, 12 dB up or down, or up to 16 free points'], ['Amplifier', 'Up to 12 dB more, as far as the song leaves room'],
  ['Limiter', 'True peak. It sees every peak coming and turns down in time'], ['Loud, not torn', 'Six loud songs, boosted and equalised: no half second with distortion you could hear, by our measurements'], ['Speaker separation', 'For built-in speakers. A sound on the left is 7 to 16 dB louder at the left ear, without it 2 to 4 dB (six loud songs, 400 to 3,200 Hz, a dummy head, speakers 14 degrees aside)'], ['With everything off', 'The song passes through bit for bit'], ['Spatial', 'Head measurements by the MIT Media Lab, for headphones'],
  ['Mac', 'Apple silicon (M1 or later), macOS 26 or newer'], ['iPhone', 'iOS 26 or newer, and a Mac to build it'], ['Android', 'Android 8.1 or newer'], ['Windows', 'Windows 10 and 11. Coming soon'], ['Price', 'Nothing. No trial, no paid version'], ['Trackers', 'None, in the app or on this page'],
] as const;
const specs = (releases: Releases) => `<section class="specs" id="specs">${head('Tech specs.', 'For the people who scroll straight to this part.')}<table><tbody>${SPECS.map(([what, how]) => `<tr><th scope="row">${what}</th><td>${what === 'Windows' && releases.windows ? 'Windows 10 and 11' : how}${what === 'With everything off' ? '. <button class="check" type="button" data-check>Check it now</button> <span role="status" data-checked></span>' : ''}</td></tr>`).join('')}</tbody></table></section>`;

const step = (title: string, text: string, drawn: string) => `<li class="step"><div class="step-text"><h4>${title}</h4>${text}</div><div class="step-picture">${drawn}</div></li>`;

function platform(which: Exclude<Platform, 'ios'>, releases: Releases, needs: string, why: string, steps: string, after: string) {
  return `<li class="platform${releases[which] ? '' : ' is-soon'}" id="${which}" data-platform="${which}"><div class="platform-top"><div><h3>${NAMES[which]}</h3><p class="needs">${needs}</p></div><div class="offer" data-offer="${which}">${offer(which, releases[which])}</div></div>
<details class="first-start"><summary>The first start, step by step</summary><p class="why">${why}</p><ol class="steps">${steps}</ol>${after}</details></li>`;
}

const mac = (releases: Releases) => platform('mac', releases, 'Needs a Mac with Apple silicon (M1 or later) and macOS 26 or newer.',
  'macOS will be suspicious once. It checks for a stamp that costs 99 dollars a year, and we do not pay Apple 99 dollars a year. Two minutes, and only this once.',
  step('Open the file and drag', '<p>Open <b>BoomBoom.dmg</b> from your Downloads. Drag the yellow icon onto the Applications folder beside it.</p>', pictures.macDrag)
  + step('Open it once. It gets refused', '<p>Open BoomBoom from Applications. macOS says it could not verify the app. That is the missing stamp. Press <b>Done</b>, not Move to Bin.</p>', pictures.macBlocked)
  + step('Tell macOS you meant it', '<p>Open <b>System Settings</b>, then <b>Privacy &amp; Security</b>. Scroll to the very bottom. Beside the line about BoomBoom, press <b>Open Anyway</b>.</p>', pictures.macSettings)
  + step('Your Mac’s password', '<p>macOS asks once more, then for your password or your finger. The question comes from macOS, and BoomBoom never sees the answer.</p>', pictures.macPassword)
  + step('That was it', '<p>BoomBoom opens, now and every time after. Search for something and press play. Signing in is optional.</p>', pictures.macOpen), '');

const windows = (releases: Releases) => platform('windows', releases, 'For Windows 10 and Windows 11.',
  'Windows warns about every program it has not seen on many computers yet, unless its maker buys a certificate. We have not. So it warns.',
  step('Run the installer', '<p>Open <b>BoomBoom-Setup.exe</b> from your browser’s downloads.</p>', pictures.windowsRun)
  + step('Press “More info”', '<p>A blue window says “Windows protected your PC” and offers only one button. Ignore the button. Press the words <b>More info</b>.</p>', pictures.windowsMore)
  + step('Press “Run anyway”', '<p>Now there is a second button. Press <b>Run anyway</b> and follow the installer.</p>', pictures.windowsAnyway)
  + step('Find it in Start', '<p>BoomBoom is in the Start menu. Open it, search for something and press play.</p>', pictures.windowsStart),
  '<p class="notice"><strong>No “More info” to press?</strong> Then your PC has Smart App Control switched on. It refuses every program without a certificate, and there is no exception for a single app. BoomBoom does not run on such a PC. Please do not switch a security feature off for us.</p>');

const android = (releases: Releases) => platform('android', releases, 'Needs Android 8.1 or newer: any phone from about 2018 on.',
  'BoomBoom does not come from the Play Store, so Android asks whether you are sure. About two minutes.',
  step('Tap the file', '<p>Download it on the phone and tap <b>BoomBoom.apk</b>. The first time, Android says this app may not install others. Tap <b>Settings</b>.</p>', pictures.androidSource)
  + step('Allow this source', '<p>Switch on <b>Allow from this source</b>, go <b>back</b>, and tap <b>Install</b>.</p>', pictures.androidAllow)
  + step('If Play Protect asks', '<p>Tap <b>More details</b>, then <b>Install anyway</b>. If it offers to scan the app first, let it.</p>', pictures.androidProtect)
  + step('Open it and pick a song', '<p>Search works straight away. Signing in is optional.</p>', pictures.androidOpen)
  + step('Allow notifications', '<p>Android asks when the first song starts. Tap <b>Allow</b>: that is the player on your lock screen, with pause and skip.</p>', pictures.androidNotify),
  `<div class="trouble"><h3>If something is not right</h3>
<details><summary>“BoomBoom can’t start yet”</summary><p>Tap <b>Open the Play Store</b> and update <b>Android System WebView</b>. Then open BoomBoom again.</p></details>
<details><summary>“App not installed”</summary><p>The phone is older than Android 8.1, or it is out of space.</p></details>
<details><summary>The music stops when the screen is off</summary><p>Some phones put apps to sleep to save battery. Open <b>Settings › Apps › BoomBoom › Battery</b> and choose <b>Unrestricted</b>, or “Don’t optimise”.</p></details></div>`);

const tick = (index: number, title: string, time: string, text: string, drawn: string) => `<li class="step"><div class="step-text"><h4><label><input type="checkbox" data-tick="${index}"><span>${title}</span></label></h4><p class="time">${time}</p>${text}</div><div class="step-picture">${drawn}</div></li>`;

const get = (releases: Releases) => `<section class="get" id="get">${head('Get BoomBoom.', 'Free. The first start takes two minutes, because your computer will ask who we are.')}<ul class="platforms" data-platforms>${mac(releases)}
<li class="platform" data-platform="ios"><div class="platform-top"><div><h3>iPhone</h3><p class="needs">Needs iOS 26 or newer, and a Mac to build it on.</p></div><div class="offer"><a class="button" href="#iphone">Show me how</a><p class="offer-facts">About an hour the first time, nearly all of it waiting</p></div></div></li>
${android(releases)}${windows(releases)}</ul></section>`;

const iphone = `<section class="iphone" id="iphone">${head('iPhone, step by step.', 'Apple lets a free Apple ID sign an app for seven days at a time. So your own Mac builds BoomBoom for you, and renews it every week by itself. No programming: one line to paste.')}
<p class="needs"><b>You need</b> a Mac, an iPhone with iOS 26 or later, its cable, and the Apple ID you already have. Allow about an hour the first time.</p>
<p class="ticks" data-ticks hidden></p>
<ol class="steps">
${tick(0, 'Get Xcode', 'The long wait. Once.', '<p>On the Mac open the <b>App Store</b>, search for <b>Xcode</b> and press <b>Get</b>. It is Apple’s own tool for building apps: free, and very large.</p><p>When it has finished, <b>open it once</b>. If it asks which platforms to add, tick <b>iOS</b> and let it finish.</p>', pictures.xcodeGet)}
${tick(1, 'Sign in to Xcode', 'Two minutes', '<p>In the menu bar at the top choose <b>Xcode › Settings › Accounts</b>. Press the <b>+</b> at the bottom left, choose <b>Apple Account</b> and sign in. You should then see a line called <b>Personal Team</b>.</p><p>Your password goes to Apple, inside Apple’s own app. BoomBoom never sees it.</p>', pictures.xcodeAccount)}
${tick(2, 'Get the iPhone ready', 'Three minutes and a restart', `<p>Connect it to the Mac with the cable and unlock it. When it asks <b>Trust This Computer?</b>, tap <b>Trust</b> and enter your passcode.</p><p>Then on the iPhone open <b>Settings › Privacy &amp; Security</b>, scroll to the very bottom, tap <b>Developer Mode</b> and turn it on. The iPhone restarts. Unlock it and tap <b>Turn On</b>.</p><p>No Developer Mode there? Leave the iPhone connected with Xcode open for a minute and look again.</p>`, `<div class="two">${pictures.phoneTrust}${pictures.phoneDeveloper}</div>`)}
${tick(3, 'Paste one line', '5 to 15 minutes. The Mac may get warm', `<p>On the Mac press <kbd>⌘</kbd> <kbd>Space</kbd>, type <b>Terminal</b> and press <kbd>Return</kbd>. Copy this line, paste it into the window that opened, and press <kbd>Return</kbd>.</p><div class="paste"><code data-line>${INSTALL_LINE.replace(/"/g, '&quot;')}</code><button type="button" class="button" data-copy>Copy the line</button></div><p>Keep the iPhone unlocked and connected. If one of the steps above is not done yet, the installer tells you which one. Do it and paste the line again.</p>`, pictures.terminal)}
${tick(4, 'Trust yourself', 'Ten seconds. Once', '<p>On the iPhone open <b>Settings › General › VPN &amp; Device Management</b>. Tap your Apple ID under <b>Developer App</b>, then <b>Trust</b>.</p><p>Open BoomBoom. Done. You have built an iPhone app.</p>', pictures.phoneCertificate)}
</ol>
<div class="weekly"><h3>Every week: nothing to do.</h3><p>The installer puts a small BoomBoom item in the Mac’s menu bar. It shows the days left and renews the app by itself. The Mac has to be on, and the iPhone near it now and then: same Wi-Fi or on the cable, and unlocked at some point.</p>
<ol class="days" aria-hidden="true"><li>7</li><li>6</li><li>5</li><li>4</li><li>3</li><li>2</li><li>1</li><li>7</li></ol></div>
<div class="after"><div><h3>Renew it by hand</h3><p>If the menu bar item says it could not renew, connect the iPhone with the cable, unlock it, and choose <b>Renew Now</b>.</p></div><div><h3>Get a newer version</h3><p>Paste the same line again. Your settings and your sign-in stay.</p></div></div>
<div class="trouble"><h3>If something does not work</h3>
<details><summary>“Untrusted Developer” when you open the app</summary><p>That is step 5.</p></details>
<details><summary>The installer finds no iPhone</summary><p>Unlock it, use the cable, and tap <b>Trust</b>.</p></details>
<details><summary>Developer Mode is not in Settings</summary><p>Keep the iPhone connected with Xcode open for a minute, then look again at the bottom of <b>Privacy &amp; Security</b>.</p></details>
<details><summary>“Unable to install”, or something about the number of apps</summary><p>A free Apple ID allows three apps installed this way. Remove one you no longer use.</p></details>
<details><summary>After a week the app does not open</summary><p>The Mac was off or the iPhone away all week. Connect the cable and choose <b>Renew Now</b> in the menu bar, or paste the line again. Nothing is lost.</p></details>
<details><summary>Xcode asks about platforms or components</summary><p>Let it install them, with <b>iOS</b> ticked. Then paste the line again.</p></details>
<details><summary>Anything else</summary><p>The installer prints where its log is. Send that file to whoever told you about BoomBoom.</p></details></div>
</section>`;

const questions = `<section class="questions" id="help">${head('Fair questions.', 'And the answers we would want.')}<div>
<details open><summary>Is it free?</summary><p>Yes. No paid version, no trial, no account with us.</p></details>
<details><summary>Is it safe?</summary><p>The source is public, all of it. Every download here shows its SHA-256, a fingerprint of the file: if yours differs, do not open it.</p></details>
<details><summary>Then why does my computer warn me?</summary><p>Because it does not know us. Apple and Microsoft vouch for makers who pay for a certificate each year. This is a personal project that does not. The warning says “unknown”, and that is accurate.</p></details>
<details><summary>What does it see of me?</summary><p>Nothing is sent to us. The app looks for a new version with a plain request for one public file, without any identifier. Signing in is optional and happens on Google’s own page, so BoomBoom never sees your password. My Top 100 lives in a private playlist in your own account, so that your devices agree on it; one switch turns that off. This website has no cookies and no trackers.</p></details>
<details><summary>What can it not do?</summary><p>Run on Macs with Intel processors, on PCs with Smart App Control switched on, or on an iPhone without a Mac somewhere near.</p></details>
</div></section>`;

const footer = `<footer class="foot"><p><b>BoomBoom</b>, a personal project. <a href="${SOURCE}">source, how it works and the fine print</a></p>
<p>The songs and covers in the pictures belong to their artists and labels, who have no part in BoomBoom. Spatial uses head measurements by Bill Gardner and Keith Martin, MIT Media Lab, 1994. Set in Atkinson Hyperlegible Next, under the SIL Open Font Licence.</p></footer>`;

export const page = (releases: Releases, found: Found) => `<a class="skip" href="#get">Skip to the downloads</a>${bar(releases)}
<main>${hero(releases, found)}${tour(found)}${sound}${apart}${notch(found)}${stage(releases, found)}${rest}${specs(releases)}${get(releases)}${iphone}${questions}</main>${footer}`;
export { PLATFORMS };
