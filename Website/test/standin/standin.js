const demo = parent.boomDemo, find = id => document.getElementById(id);
find('where').textContent = location.search;
find('play').onclick = () => demo.isPlaying() ? demo.pause() : demo.play();
find('bass').onclick = () => demo.apply({ isEnabled: true, gains: [6, 5, 4, 2.5, 1, 0, 0, 0, 0, 0] });
find('close').onclick = () => parent.postMessage({ boom: 'close' }, location.origin);
const show = () => { find('out').textContent = JSON.stringify({ isPlaying: demo.isPlaying(), position: +demo.position().toFixed(1), ...demo.levels(), gains: demo.settings().gains }, null, 1); };
demo.onChange(show); setInterval(show, 100); show();
