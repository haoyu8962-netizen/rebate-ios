// 本机专用页面，独立于锁定的 H5 一致性批次。只根据桥实际返回的逐张统计选择提示。
(() => {
  'use strict';
  const params = new URLSearchParams(location.search);
  const host = params.get('host');
  const bridge = window.__REBATE_BRIDGE__;
  if (!bridge || params.get('interaction') !== 'ios' || !['standalone', 'overlay'].includes(host)) return;
  const result = {host, web: [], prompts: []};
  window.__PHOTO_OBSERVATION__ = result;
  const save = document.querySelector('#save');
  const close = document.querySelector('#close');
  const feedback = document.querySelector('#feedback');
  document.body.className = host;
  document.querySelector('#host').textContent = host === 'overlay' ? '本机联调 · 弹层' : '本机联调 · 独立页面';
  document.querySelector('main').hidden = false;
  const urls = [0, 1, 2].map(i => 'https://example.com/conformance-' + i + '.png');
  function show(key, text) {
    feedback.textContent = text;
    result.prompts.push(key);
  }
  save.addEventListener('click', async () => {
    save.disabled = true;
    close.hidden = false;
    const reply = await bridge.postMessage({v: 1, id: 'photo-save', method: 'media.saveImage', params: {urls}});
    result.web.push(reply);
    const data = reply.data;
    if (!data || data.cancelled || !data.total || data.succeeded + data.failed !== data.total) return;
    if (!data.succeeded) {
      show('share.save_images.failed', '图片保存失败，请稍后重试');
    } else if (data.failed) {
      show('share.save_images.partial', '已保存 ' + data.succeeded + '/' + data.total + ' 张图片，其余保存失败');
    } else {
      show('share.saved', '已保存 ' + data.succeeded + ' 张图片到相册');
    }
  }, {once: true});
  close.addEventListener('click', async () => {
    close.disabled = true;
    const reply = await bridge.postMessage({v: 1, id: 'photo-close', method: 'nav.close', params: {}});
    result.web.push(reply);
  }, {once: true});
})();
