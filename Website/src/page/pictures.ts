// The drawn pictures beside the steps: what the visitor is about to see, with the place to click ringed in yellow.
import { mark } from './parts.ts';

const picture = (label: string, inside: string, kind = '') => `<div class="picture ${kind}" role="img" aria-label="${label}"><div aria-hidden="true">${inside}</div></div>`;
const icon = `<span class="app-icon">${mark()}</span>`;
const lights = '<span class="lights"><i></i><i></i><i></i></span>';
const here = (text: string) => `<b class="here">${text}</b>`;
const button = (text: string, isMain = false) => `<b class="${isMain ? 'main' : ''}">${text}</b>`;
const macWindow = (title: string, inside: string, kind = '') => `<div class="mac-window ${kind}"><header>${lights}<span>${title}</span></header>${inside}</div>`;
const phone = (inside: string, kind = '') => `<div class="phone ${kind}">${inside}</div>`;
const row = (text: string, end = '›') => `<p class="row"><span>${text}</span><span>${end}</span></p>`;
const rowHere = (text: string, end = '›') => `<p class="row here"><span>${text}</span><span>${end}</span></p>`;
const hand = '<svg class="arrow" viewBox="0 0 90 30"><path d="M3 15h78M68 4l14 11-14 11"/></svg>';

export const pictures = {
  macDrag: picture('The opened disk image: the BoomBoom icon on the left, an arrow, and the Applications folder on the right', macWindow('BoomBoom', `<div class="drag"><figure>${icon}<figcaption>BoomBoom</figcaption></figure>${hand}<figure><span class="folder here">A</span><figcaption>Applications</figcaption></figure></div>`)),
  macBlocked: picture('A macOS message: BoomBoom Not Opened. The buttons are Done and Move to Bin; Done is ringed', `<div class="mac-alert">${icon}<h5>“BoomBoom” Not Opened</h5><p>Apple could not verify “BoomBoom” is free of malware that may harm your Mac or compromise your privacy.</p><div class="stack">${here('Done')}${button('Move to Bin')}</div></div>`),
  macSettings: picture('System Settings, Privacy & Security, scrolled to the bottom: a line saying BoomBoom was blocked, with the button Open Anyway ringed', macWindow('Privacy &amp; Security', `<div class="settings"><nav><p>General</p><p>Appearance</p><p class="on">Privacy &amp; Security</p><p>Notifications</p></nav><section><h6>Security</h6><div class="group"><p>“BoomBoom” was blocked to protect your Mac.</p>${here('Open Anyway')}</div></section></div>`, 'wide')),
  macPassword: picture('A macOS message asking for the Mac’s password, with the button Open Anyway', `<div class="mac-alert"><span class="lock"></span><h5>Privacy &amp; Security</h5><p>Enter your password to allow this.</p><p class="field">••••••••</p><div class="side">${button('Cancel')}${here('OK')}</div></div>`),
  macOpen: picture('BoomBoom, open and playing', macWindow('BoomBoom', `<div class="mini-app"><nav><i></i><i></i><i></i><i></i></nav><section><i></i><i></i><i></i></section><footer>${icon}<span></span></footer></div>`, 'dark')),

  windowsRun: picture('The downloaded file BoomBoom-Setup in the browser’s list of downloads', `<div class="win-list"><h6>Downloads</h6><p class="here">${icon}<span>BoomBoom-Setup.exe<small>Open file</small></span></p></div>`, 'win'),
  windowsMore: picture('A blue Windows message: Windows protected your PC. The link More info is ringed', `<div class="win-blue"><h5>Windows protected your PC</h5><p>Microsoft Defender SmartScreen prevented an unrecognised app from starting. Running this app might put your PC at risk.</p><p><b class="link here">More info</b></p><div>${button('Don’t run')}</div></div>`, 'win'),
  windowsAnyway: picture('The same message after More info: the app’s name, an unknown publisher, and the button Run anyway, ringed', `<div class="win-blue"><h5>Windows protected your PC</h5><p>App: BoomBoom-Setup.exe<br>Publisher: Unknown publisher</p><div>${here('Run anyway')}${button('Don’t run')}</div></div>`, 'win'),
  windowsStart: picture('The Start menu with BoomBoom in it', `<div class="win-start"><p>Type here to search</p><div><i></i><i></i><span class="here">${icon}<small>BoomBoom</small></span><i></i><i></i><i></i></div></div>`, 'win'),

  androidSource: picture('An Android message: your phone is not allowed to install apps from this source. The button Settings is ringed', phone(`<div class="sheet"><p>For your security, your phone currently isn’t allowed to install unknown apps from this source.</p><div class="side">${button('Cancel')}${here('Settings')}</div></div>`)),
  androidAllow: picture('The setting Allow from this source, with its switch ringed', phone(`<h6>Install unknown apps</h6><p class="row here"><span>Allow from this source</span><i class="switch"></i></p>`)),
  androidProtect: picture('Google Play Protect asks: More details, then Install anyway', phone(`<div class="sheet"><h6>Unknown app blocked</h6><p>Play Protect hasn’t seen this app before.</p><p>${here('More details')}</p><p>${here('Install anyway')}</p></div>`)),
  androidOpen: picture('App installed, with the button Open ringed', phone(`<div class="sheet">${icon}<h6>App installed.</h6><div class="side">${button('Done')}${here('Open')}</div></div>`)),
  androidNotify: picture('Android asks whether BoomBoom may send notifications. Allow is ringed', phone(`<div class="sheet"><h6>Allow BoomBoom to send you notifications?</h6><p>${here('Allow')}</p><p>${button('Don’t allow')}</p></div>`)),

  xcodeGet: picture('The Mac App Store page of Xcode with the button Get ringed', macWindow('App Store', `<div class="store"><span class="hammer"></span><div><h5>Xcode</h5><p>Developer Tools</p>${here('Get')}</div></div>`)),
  xcodeAccount: picture('Xcode’s Settings, the tab Accounts: a plus button at the bottom left, and a line Personal Team', macWindow('Accounts', `<div class="settings"><nav><p class="on">Your Apple Account</p><p class="plus"><b class="here">+</b></p></nav><section><h6>Team</h6><div class="group"><p>Your Name (Personal Team)</p></div></section></div>`, 'wide')),
  phoneTrust: picture('The iPhone asks: Trust This Computer? Trust is ringed', phone(`<div class="sheet"><h6>Trust This Computer?</h6><p>Your settings and data will be accessible from this computer when connected.</p><div class="side">${here('Trust')}${button('Don’t Trust')}</div></div>`)),
  phoneDeveloper: picture('The iPhone’s settings, Privacy & Security, at the very bottom: Developer Mode, ringed', phone(`<h6>Privacy &amp; Security</h6>${row('App Privacy Report', 'Off ›')}${row('Lockdown Mode', 'Off ›')}${rowHere('Developer Mode', 'Off ›')}`)),
  terminal: picture('A Terminal window with the pasted line, and the installer’s four steps ticking by', macWindow('Terminal', `<pre>% bash -c "$(curl -fsSL <span>getboomboom…/iphone.sh</span>)"
<b>BoomBoom installer</b>
<em>1 of 4  Xcode</em>
<em>2 of 4  Your Apple ID</em>
<em>3 of 4  Your iPhone</em>
<em>4 of 4  Building</em> <u></u></pre>`, 'dark')),
  phoneCertificate: picture('The iPhone’s settings, VPN & Device Management: your Apple ID under Developer App, then Trust', phone(`<h6>VPN &amp; Device Management</h6><p class="note">Developer App</p>${row('Apple Development: you')}<p class="trust">${here('Trust')}</p>`)),
};
