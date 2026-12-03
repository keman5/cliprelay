import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { createRequire } from 'node:module';
import { homedir } from 'node:os';
import { join } from 'node:path';
const require = createRequire(import.meta.url);
const runtimePlaywright = join(homedir(), '.cache/codex-runtimes/codex-primary-runtime/dependencies/node/node_modules/playwright');
const { chromium } = require(process.env.PLAYWRIGHT_MODULE || runtimePlaywright);
const base = process.argv[2] || 'http://localhost:8787';
const browser = await chromium.launch({ headless: true, executablePath: '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge', args: ['--no-first-run'] });
const username = 'verify_ui_' + randomBytes(5).toString('hex');
const password = randomBytes(9).toString('hex');
console.log('Test user (cleanup via D1): ' + username);
const errors = [];
try {
  const context = await browser.newContext();
  const page = await context.newPage();
  page.on('pageerror', error => errors.push(error.message));
  await page.goto(base);
  await page.getByRole('heading', { name: '欢迎使用 ClipNote 云端剪切板' }).waitFor();
  assert.equal(await page.getByText(/demo|演示账号|已注册账号状态/i).count(), 0);
  await page.getByRole('button', { name: '登录 / 注册新账号', exact: true }).click();
  await page.getByRole('button', { name: '免邮箱注册账号', exact: true }).click();
  await page.locator('#auth-username-input').fill(username);
  await page.locator('#auth-password-input').fill(password);
  await page.getByRole('button', { name: '完成注册并登录', exact: true }).click();
  const composer = page.locator('#clipboard-composer-textarea');
  const composerTags = page.locator('#composer-tags-input');
  await composer.waitFor();
  await composerTags.fill('测试, 来源');
  await composer.press('Enter');
  await page.getByRole('alert').filter({ hasText: '剪切板内容不能为空' }).waitFor();
  assert.equal(await composerTags.inputValue(), '测试, 来源');
  await page.locator('#clipboard-composer-textarea').fill('后台 Edge 验证：真实账号持久化');
  await composerTags.press('Enter');
  await page.getByRole('status').filter({ hasText: '已归档至' }).waitFor();
  await page.getByText('后台 Edge 验证：真实账号持久化', { exact: true }).waitFor();
  assert.equal(await composer.inputValue(), '');
  assert.equal(await composerTags.inputValue(), '');

  const staleTab = await context.newPage();
  await staleTab.goto(base);
  const staleComposer = staleTab.locator('#clipboard-composer-textarea');
  await staleComposer.waitFor();

  await composer.fill('同一个会话的第二次保存');
  await composer.press('Enter');
  await page.getByText('同一个会话的第二次保存', { exact: true }).waitFor();

  await staleComposer.fill('旧页面的草稿');
  const conflict = staleTab.waitForResponse(response =>
    new URL(response.url()).pathname === '/api/workspace' && response.request().method() === 'PUT');
  await staleComposer.press('Enter');
  assert.equal((await conflict).status(), 409);
  await staleTab.getByRole('alert').filter({ hasText: '云端数据已有更新' }).waitFor();
  assert.equal(await staleComposer.inputValue(), '旧页面的草稿');
  await staleTab.close();

  await page.reload();
  await page.getByText('同一个会话的第二次保存', { exact: true }).waitFor();
  await page.getByText('后台 Edge 验证：真实账号持久化', { exact: true }).waitFor();

  await page.getByRole('navigation', { name: '主导航' })
    .getByRole('button', { name: '分类管理', exact: true }).click();
  const categories = page.getByRole('dialog', { name: '分类管理' });
  await categories.getByLabel('新增分类名称').fill('回归分类');
  await categories.getByRole('button', { name: '新增分类', exact: true }).click();
  await categories.getByText('回归分类', { exact: true }).waitFor();
  await categories.getByRole('button', { name: '完成', exact: true }).click();
  await page.locator('#composer-category-select').selectOption('回归分类');
  for (let index = 1; index <= 4; index++) {
    await composer.fill(`分类筛选回归 ${index}`);
    await composerTags.fill('组合筛选');
    await composer.press('Enter');
    await page.getByRole('status').filter({ hasText: '已归档至' }).waitFor();
  }
  await page.locator('#page-size-select').selectOption('5');
  const currentPage = page.locator('[aria-current="page"]');
  await page.getByRole('button', { name: '下一页', exact: true }).click();
  assert.equal(await currentPage.innerText(), '2');
  const search = page.getByRole('searchbox');
  await search.fill('分类筛选回归');
  assert.equal(await currentPage.innerText(), '1');
  await page.getByText('筛选结果 4 条', { exact: true }).waitFor();
  await page.getByRole('tab', { name: /^回归分类 \(4\)$/ }).click();
  await page.getByRole('button', { name: /^#组合筛选$/ }).first().click();
  await page.getByRole('button', { name: /^标签: #组合筛选$/ }).waitFor();
  await search.fill('没有匹配');
  await page.getByRole('button', { name: '重置全部筛选条件', exact: true }).click();
  assert.equal(await search.inputValue(), '');
  assert.equal(await currentPage.innerText(), '1');
  await page.getByText('筛选结果 6 条', { exact: true }).waitFor();

  await composer.fill('重新登录前的草稿');
  await composerTags.fill('登录后清空');
  await page.getByRole('button', { name: /切换账号/ }).click();
  await page.getByRole('button', { name: '登录已有账号', exact: true }).click();
  await page.locator('#auth-username-input').fill(username);
  await page.locator('#auth-password-input').fill(password);
  await page.getByRole('button', { name: '立即登录', exact: true }).click();
  await page.getByRole('dialog').waitFor({ state: 'hidden' });
  assert.equal(await composer.inputValue(), '');
  assert.equal(await composerTags.inputValue(), '');
  await page.getByRole('button', { name: /切换账号/ }).click();
  await page.getByRole('button', { name: '退出登录', exact: true }).click();
  await page.getByRole('heading', { name: '欢迎使用 ClipNote 云端剪切板' }).waitFor();
  await page.getByRole('button', { name: '登录已有账号', exact: true }).click();
  await page.locator('#auth-username-input').fill(username);
  await page.locator('#auth-password-input').fill(password);
  await page.getByRole('button', { name: '立即登录', exact: true }).click();
  await page.getByText('分类筛选回归 4', { exact: true }).waitFor();
  await search.fill('后台 Edge 验证：真实账号持久化');
  await page.getByText('后台 Edge 验证：真实账号持久化', { exact: true }).waitFor();
  await search.fill('');
  const testCategory = page.getByRole('tab', { name: /^回归分类 \(/ });
  const clear = page.getByRole('button', { name: '全部清空', exact: true });
  const confirmClear = page.getByRole('button', { name: '确认清空', exact: true });
  await testCategory.click();
  await clear.click();
  await confirmClear.waitFor();
  await page.getByRole('tab', { name: /^全部 \(/ }).click();
  await confirmClear.waitFor({ state: 'hidden' });
  await testCategory.click();
  await search.fill('分类筛选回归 1');
  await page.getByText('筛选结果 1 条', { exact: true }).waitFor();
  await clear.click();
  await confirmClear.click();
  await page.getByRole('tab', { name: '回归分类 (0)', exact: true }).waitFor();
  await page.getByRole('tab', { name: '全部 (2)', exact: true }).click();
  await search.fill('');
  await page.getByText('后台 Edge 验证：真实账号持久化', { exact: true }).waitFor();

  const categoryBeforeRename = page.getByRole('tab', { name: '回归分类 (0)', exact: true });
  await categoryBeforeRename.click();
  await page.locator('#composer-category-select').selectOption('回归分类');
  const categoryTabWithOldData = await context.newPage();
  await categoryTabWithOldData.goto(base);
  const oldCategory = categoryTabWithOldData.getByRole('tab', { name: '回归分类 (0)', exact: true });
  await oldCategory.click();
  await categoryTabWithOldData.locator('#composer-category-select').selectOption('回归分类');

  await page.getByRole('navigation', { name: '主导航' }).getByRole('button', { name: '分类管理', exact: true }).click();
  await categories.getByRole('button', { name: '重命名分类 回归分类' }).click();
  const nameInput = categories.getByLabel('修改分类 回归分类 名称');
  const rename = categories.getByRole('button', { name: '确认重命名 回归分类' });
  await nameInput.fill('ALL');
  await rename.click();
  await categories.getByRole('alert').filter({ hasText: '该分类名称为系统保留名称' }).waitFor();
  await nameInput.fill('已改名分类');
  await rename.click();
  await categories.getByText('已改名分类', { exact: true }).waitFor();
  await categories.getByRole('button', { name: '完成', exact: true }).click();
  const renamed = page.getByRole('tab', { name: '已改名分类 (0)', exact: true });
  assert.equal(await renamed.getAttribute('aria-selected'), 'true');
  assert.equal(await page.locator('#composer-category-select').inputValue(), '已改名分类');

  await categoryTabWithOldData.getByRole('navigation', { name: '主导航' })
    .getByRole('button', { name: '分类管理', exact: true }).click();
  const oldManager = categoryTabWithOldData.getByRole('dialog', { name: '分类管理' });
  await oldManager.getByRole('button', { name: '删除分类 回归分类' }).click();
  await oldManager.getByRole('alert').filter({ hasText: '保存失败' }).waitFor();
  await oldManager.getByRole('button', { name: '完成', exact: true }).click();
  assert.equal(await oldCategory.getAttribute('aria-selected'), 'true');
  assert.equal(await categoryTabWithOldData.locator('#composer-category-select').inputValue(), '回归分类');
  await categoryTabWithOldData.close();

  await page.getByRole('navigation', { name: '主导航' }).getByRole('button', { name: '分类管理', exact: true }).click();
  await categories.getByRole('button', { name: '删除分类 已改名分类' }).click();
  await categories.getByText('已改名分类', { exact: true }).waitFor({ state: 'hidden' });
  await categories.getByRole('button', { name: '完成', exact: true }).click();
  assert.equal(await page.getByRole('tab', { name: '全部 (2)', exact: true }).getAttribute('aria-selected'), 'true');
  assert.equal(await page.locator('#composer-category-select').inputValue(), '未分类');

  await page.getByRole('navigation', { name: '主导航' }).getByRole('button', { name: '分类管理', exact: true }).click();
  await categories.getByLabel('新增分类名称').fill('原账号专用分类');
  await categories.getByRole('button', { name: '新增分类', exact: true }).click();
  await categories.getByText('原账号专用分类', { exact: true }).waitFor();
  await categories.getByRole('button', { name: '完成', exact: true }).click();
  await page.locator('#composer-category-select').selectOption('原账号专用分类');
  await page.getByRole('button', { name: /切换账号/ }).click();
  await page.getByRole('button', { name: '免邮箱注册账号', exact: true }).click();
  await page.locator('#auth-username-input').fill(username + '_b');
  await page.locator('#auth-password-input').fill(password);
  await page.getByRole('button', { name: '完成注册并登录', exact: true }).click();
  await page.getByRole('dialog').waitFor({ state: 'hidden' });
  assert.equal(await page.locator('#composer-category-select').inputValue(), '未分类');
  await composer.fill('另一个账号的条目');
  await composer.press('Enter');
  await page.getByRole('status').filter({ hasText: '已归档至「未分类」' }).waitFor();
  assert.equal(await page.getByRole('tab', { name: /^原账号专用分类 \(/ }).count(), 0);
  await page.evaluate(() => {
    Object.defineProperty(navigator.clipboard, 'writeText', {
      value: async (text) => { window.verifiedClipboardText = text; },
    });
  });
  const copyEntry = page.getByRole('button', { name: '复制条目 另一个账号的条目', exact: true });
  await copyEntry.click();
  await copyEntry.getByText('已复制', { exact: true }).waitFor();
  assert.equal(await page.evaluate(() => window.verifiedClipboardText), '另一个账号的条目');

  const ownEntry = copyEntry.locator('xpath=ancestor::article');
  await ownEntry.getByRole('button', { name: '添加标签', exact: true }).click();
  const inlineTag = ownEntry.getByLabel('输入新标签名称');
  await inlineTag.fill('##');
  await inlineTag.press('Enter');
  await ownEntry.getByRole('alert').filter({ hasText: '标签名称不能为空' }).waitFor();
  assert.equal(await inlineTag.inputValue(), '##');
  const tag = 'abcdefghijklmnopqrstuvwx';
  await inlineTag.fill(tag);
  await inlineTag.press('Enter');
  await ownEntry.getByRole('button', { name: '#' + tag, exact: true }).waitFor();
  await inlineTag.waitFor({ state: 'hidden' });

  const overflowTags = Array.from({ length: 101 }, (_, index) => 'tag_' + index).join(',');
  await composer.fill('超过标签上限的草稿');
  await composerTags.fill(overflowTags);
  await composer.press('Enter');
  await page.getByRole('alert').filter({ hasText: '每条记录最多保存 100 个标签' }).waitFor();
  assert.equal(await composer.inputValue(), '超过标签上限的草稿');
  assert.equal(await composerTags.inputValue(), overflowTags);
  assert.deepEqual(errors, []);
  await page.setViewportSize({ width: 390, height: 844 });
  assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth));
  await context.close();
  console.log('PASS: Edge account, draft, persistence, history, category and tag updates, stale-tab conflicts, and mobile width');
  console.log('Test users (cleanup via D1): ' + [username, username + '_b'].join(', '));
} finally { await browser.close(); }
