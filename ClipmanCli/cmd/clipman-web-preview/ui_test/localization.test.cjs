const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

function loadLocalization() {
  const context = {};
  vm.runInNewContext(fs.readFileSync(path.join(__dirname, '../ui/localizations.js'), 'utf8'), context);
  vm.runInNewContext(fs.readFileSync(path.join(__dirname, '../ui/localization.js'), 'utf8'), context);
  return context.ClipmanLocalization;
}

test('browser language follows simplified Chinese and keeps traditional Chinese on English', () => {
  const L = loadLocalization();
  assert.equal(L.resolveLanguage(['zh-CN']), 'zh-CN');
  assert.equal(L.resolveLanguage(['zh-Hans-CN']), 'zh-CN');
  assert.equal(L.resolveLanguage(['zh-SG']), 'zh-CN');
  assert.equal(L.resolveLanguage(['zh']), 'zh-CN');
  assert.equal(L.resolveLanguage(['fr-FR', 'zh-CN', 'en-US']), 'zh-CN');
  assert.equal(L.resolveLanguage(['zh-TW', 'en-US']), 'en');
  assert.equal(L.resolveLanguage(['zh-HK']), 'en');
  assert.equal(L.resolveLanguage(['zh-MO']), 'en');
  assert.equal(L.resolveLanguage(['zh-Hant-TW']), 'en');
  assert.equal(L.resolveLanguage(['en-US']), 'en');
  assert.equal(L.resolveLanguage(['ja-JP']), 'en');
});

test('catalog translates known sentences, formats placeholders and falls back to English', () => {
  const L = loadLocalization();
  L.load(['zh-CN']);
  assert.equal(L.language, 'zh-CN');
  assert.equal(L.t('Connect'), '连接');
  assert.equal(L.t('History'), '历史记录');
  assert.equal(L.t('Not a translated sentence'), 'Not a translated sentence');
  assert.equal(L.format('Page {0} of {1}.', 2, 5), '第 2 页，共 5 页。');
  assert.equal(L.format('{0} (opens in new tab)', 'https://example.com'), 'https://example.com（在新标签页中打开）');
});

test('English browser locales keep English and fall back to the key', () => {
  const L = loadLocalization();
  assert.equal(L.load(['en-US']), 'en');
  assert.equal(L.t('Connect'), 'Connect');
  assert.equal(L.format('Page {0} of {1}.', 1, 3), 'Page 1 of 3.');
});

test('apply translates text and aria-label attributes', () => {
  const L = loadLocalization();
  L.load(['zh-CN']);
  const textNode = { textContent: '', getAttribute: name => (name === 'data-i18n' ? 'Connect' : null), setAttribute() {} };
  const ariaNode = { setAttribute(name, value) { this[name] = value; }, getAttribute: name => (name === 'data-i18n-aria-label' ? 'Paxclip status' : null) };
  const root = {
    querySelectorAll(selector) {
      if (selector === '[data-i18n]') return [textNode];
      if (selector === '[data-i18n-aria-label]') return [ariaNode];
      return [];
    }
  };
  L.apply(root);
  assert.equal(textNode.textContent, '连接');
  assert.equal(ariaNode['aria-label'], 'Paxclip 状态');
});