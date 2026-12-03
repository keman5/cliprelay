import { useReducer, useState } from 'react';
import {
  addClipboardItem,
  existingCategory,
  type AddItemInput,
  toggleFavoriteItem,
  deleteClipboardItem,
  clearAllClipboardItems,
  addTagToItem,
  removeTagFromItem,
  updateItemCategory,
  addCategory,
  renameCategory,
  deleteCategory,
  buildTimelineBuckets,
} from './utils/clipboardLogic';
import { ClipboardComposer, type ComposerSaveResult } from './components/ClipboardComposer';
import { TimelineSidebar } from './components/TimelineSidebar';
import { ClipboardHistory } from './components/ClipboardHistory';
import { AuthModal } from './components/AuthModal';
import { CategoryManagerModal } from './components/CategoryManagerModal';

import { DEFAULT_CATEGORY, INITIAL_LOCKOUT_HOURS, LOGIN_FAILURE_LIMIT, MAX_CONTENT_LENGTH, MAX_ITEMS_PER_ACCOUNT, MAX_PASSWORD_LENGTH, MIN_PASSWORD_LENGTH, type AuthMode, type UserAccount, type ValidationResult } from '../shared/clipnote';
import { initialHistoryView, reduceHistoryView } from './utils/historyView';
import { useWorkspace } from './utils/useWorkspace';

export default function App() {
  const { session, loading, saving, networkError, authenticate, logout, editAccount } = useWorkspace();
  const currentUser = session?.account ?? null;
  const rememberMe = session?.remember ?? false;

  const [preferredComposerCategory, setComposerCategory] = useState(DEFAULT_CATEGORY);
  const [composerSession, setComposerSession] = useState(0);

  const [history, dispatchHistory] = useReducer(reduceHistoryView, initialHistoryView);
  const { categoryTab, timelineKey, clearScope } = history;

  // UI Modals & Confirmation state
  const [isAuthModalOpen, setIsAuthModalOpen] = useState<boolean>(false);
  const [isCategoryModalOpen, setIsCategoryModalOpen] = useState<boolean>(false);

  const handleAuth = async (mode: AuthMode, username: string, password: string, remember: boolean) => {
    const result = await authenticate(mode, username, password, remember);
    if (result.ok) {
      dispatchHistory({ type: 'authenticate' });
      setComposerSession((session) => session + 1);
      setIsAuthModalOpen(false);
    }
    return result;
  };
  const handleLogin = (username: string, password: string, remember: boolean) => handleAuth('login', username, password, remember);
  const handleRegister = (username: string, password: string, remember: boolean) => handleAuth('register', username, password, remember);
  const handleLogout = async () => {
    if (!await logout()) return;
    dispatchHistory({ type: 'cancelClear' });
    setIsAuthModalOpen(true);
  };

  const handleCreateEntry = async (input: AddItemInput): Promise<ComposerSaveResult | undefined> => {
    const change = await editAccount((account) => addClipboardItem(account, input), (result) => result.ok);
    if (!change) return;
    const { result, saved } = change;
    if (!result.ok) return { error: result.error };
    if (!saved) return;
    dispatchHistory({ type: 'filter', filters: { timelineKey: 'ALL' } });
    return { category: result.item.category, count: result.account.items.length };
  };

  // Item Mutations
  const handleToggleFavorite = (itemId: string) => editAccount((account) => toggleFavoriteItem(account, itemId));
  const handleDeleteItem = (itemId: string) => editAccount((account) => deleteClipboardItem(account, itemId));

  const handleClearAllConfirmed = async () => {
    if (clearScope === null) return;
    const change = await editAccount((account) => clearAllClipboardItems(account, clearScope));
    if (!change?.saved) return;
    dispatchHistory({ type: 'cancelClear' });
    dispatchHistory({ type: 'page', page: 1 });
  };

  const handleAddTag = async (itemId: string, tag: string): Promise<ValidationResult> => {
    const change = await editAccount((account) => addTagToItem(account, itemId, tag), (result) => result.changed === true);
    if (!change) return { valid: false, error: '未登录' };
    if (change.result.changed && !change.saved) return { valid: false };
    return change.result;
  };
  const handleRemoveTag = (itemId: string, tag: string) =>
    editAccount((account) => removeTagFromItem(account, itemId, tag), (changed) => changed);
  const handleChangeItemCategory = (itemId: string, category: string) =>
    editAccount((account) => updateItemCategory(account, itemId, category), (changed) => changed);

  // Category Management
  const saveCategoryChange = async (edit: (account: UserAccount) => ValidationResult): Promise<ValidationResult> => {
    const change = await editAccount(edit, (result) => result.valid);
    if (!change) return { valid: false, error: '未登录' };
    if (change.result.valid && !change.saved) return { valid: false, error: '保存失败，请查看页面提示后重试' };
    return change.result;
  };

  const handleAddCategory = (name: string) => saveCategoryChange((account) => addCategory(account, name));

  const handleRenameCategory = async (oldName: string, newName: string) => {
    const category = newName.trim();
    const result = await saveCategoryChange((account) => renameCategory(account, oldName, category));
    if (result.valid) {
      dispatchHistory({ type: 'replaceCategory', previous: oldName, category });
      setComposerCategory((selected) => selected === oldName ? category : selected);
    }
    return result;
  };

  const handleDeleteCategory = async (name: string) => {
    const result = await saveCategoryChange((account) => deleteCategory(account, name)
      ? { valid: true }
      : { valid: false, error: '该分类不存在或不可删除' });
    if (result.valid) {
      dispatchHistory({ type: 'replaceCategory', previous: name, category: 'ALL' });
      setComposerCategory((selected) => selected === name ? DEFAULT_CATEGORY : selected);
    }
    return result;
  };

  // Compute derived data
  const allItems = currentUser?.items ?? [];
  const categories = currentUser?.categories ?? [DEFAULT_CATEGORY];
  const composerCategory = existingCategory(categories, preferredComposerCategory);
  const timelineBuckets = buildTimelineBuckets(allItems);
  const favoriteCount = allItems.filter((it) => it.favorite).length;


  return (
    <div className="min-h-screen flex flex-col bg-[#FAFAFA] text-neutral-900">
      {/* Strict 3-Zone Top Bar Contract */}
      <header className="flex flex-wrap items-center justify-between gap-4 px-4 sm:px-6 py-3.5 bg-white border-b border-neutral-200">
        {/* Zone 1: Single text element wordmark */}
        <a
          href="#top"
          onClick={(e) => {
            e.preventDefault();
            dispatchHistory({ type: 'reset' });
          }}
          className="text-base font-bold tracking-tight text-neutral-900 whitespace-nowrap shrink-0"
        >
          ClipNote 极简剪切板
        </a>

        {/* Zone 2: 4 concise single-line navigation links */}
        <nav
          aria-label="主导航"
          className="hidden md:flex items-center gap-6 text-xs font-medium text-neutral-600"
        >
          <button
            type="button"
            onClick={() => {
              dispatchHistory({ type: 'filter', filters: { categoryTab: 'ALL', timelineKey: 'ALL' } });
            }}
            className={`hover:text-neutral-900 transition-colors whitespace-nowrap shrink-0 ${
              categoryTab === 'ALL' && timelineKey === 'ALL'
                ? 'text-neutral-900 underline underline-offset-4'
                : ''
            }`}
          >
            全部记录
          </button>
          <button
            type="button"
            onClick={() => {
              dispatchHistory({ type: 'filter', filters: { categoryTab: 'FAVORITES' } });
            }}
            className={`hover:text-neutral-900 transition-colors whitespace-nowrap shrink-0 ${
              categoryTab === 'FAVORITES'
                ? 'text-neutral-900 underline underline-offset-4'
                : ''
            }`}
          >
            收藏夹 ({favoriteCount})
          </button>
          <button
            type="button"
            onClick={() => setIsCategoryModalOpen(true)}
            className="hover:text-neutral-900 transition-colors whitespace-nowrap shrink-0"
          >
            分类管理
          </button>
          <button
            type="button"
            onClick={() => setIsAuthModalOpen(true)}
            className="hover:text-neutral-900 transition-colors whitespace-nowrap shrink-0"
          >
            账号与安全
          </button>
        </nav>

        {/* Zone 3: 1 primary action button */}
        <div className="flex items-center shrink-0 max-w-full">
          <button
            type="button"
            onClick={() => setIsAuthModalOpen(true)}
            className="py-2 px-4 text-xs font-medium text-white bg-neutral-900 hover:bg-neutral-800 rounded-md transition-colors whitespace-nowrap shrink-0 max-w-full truncate"
          >
            {currentUser ? `切换账号 (@${currentUser.username})` : '登录 / 免邮箱注册'}
          </button>
        </div>
      </header>

      {/* Main Content Container */}
      <main className="flex-1 w-full max-w-[1360px] mx-auto px-4 sm:px-6 py-6">
        {saving && <p role="status" className="mb-3 text-sm text-neutral-500">正在保存到云端…</p>}
        {networkError && <p role="alert" className="mb-4 p-3 bg-red-50 text-red-700 text-sm">{networkError} <button type="button" className="underline" onClick={() => window.location.reload()}>重新加载云端数据</button></p>}
        {loading ? <p role="status" className="text-center p-12">正在连接 ClipNote…</p> : !currentUser ? (
          /* Logged-out Minimalist Landing Prompt */
          <div className="max-w-lg mx-auto my-12 bg-white border border-neutral-200 rounded-lg p-8 text-center space-y-4">
            <h1 className="text-xl font-semibold text-neutral-900">
              欢迎使用 ClipNote 云端剪切板
            </h1>
            <p className="text-sm text-neutral-600 leading-relaxed">
              无需邮箱验证即可注册专属账号（密码长度 {MIN_PASSWORD_LENGTH}-{MAX_PASSWORD_LENGTH} 个字符，已注册账号不可重复注册，密码连续输错 {LOGIN_FAILURE_LIMIT} 次暂停登录 {INITIAL_LOCKOUT_HOURS} 小时，之后每次输错暂停时间翻倍）。每个账号支持保存最多 {MAX_ITEMS_PER_ACCOUNT} 条记录。
            </p>
            <div className="flex items-center justify-center gap-3 pt-2">
              <button
                type="button"
                onClick={() => setIsAuthModalOpen(true)}
                className="py-2.5 px-5 text-xs font-medium text-white bg-neutral-900 hover:bg-neutral-800 rounded-md transition-colors whitespace-nowrap"
              >
                登录 / 注册新账号
              </button>

            </div>
          </div>
        ) : (
          <div inert={saving} aria-busy={saving} className="flex flex-col lg:flex-row items-stretch gap-6">
            {/* Left Sidebar: Chronological Timeline */}
            <TimelineSidebar
              buckets={timelineBuckets}
              activeTimelineKey={timelineKey}
              totalItemsCount={allItems.length}
              favoriteCount={favoriteCount}
              username={currentUser.username}
              rememberMe={rememberMe}
              onSelectTimeline={(key) => {
                dispatchHistory({ type: 'filter', filters: { timelineKey: key } });
              }}
            />

            {/* Right Workspace Column */}
            <div className="order-1 lg:order-2 flex-1 min-w-0 space-y-5">
              <ClipboardComposer
                key={composerSession}
                categories={categories}
                category={composerCategory}
                onCategoryChange={setComposerCategory}
                itemCount={allItems.length}
                onSave={handleCreateEntry}
              />

              <ClipboardHistory
                allItems={allItems}
                categories={categories}
                favoriteCount={favoriteCount}
                timelineBuckets={timelineBuckets}
                history={history}
                dispatchHistory={dispatchHistory}
                onManageCategories={() => setIsCategoryModalOpen(true)}
                onClear={handleClearAllConfirmed}
                itemActions={{
                  onToggleFavorite: handleToggleFavorite,
                  onDelete: handleDeleteItem,
                  onChangeCategory: handleChangeItemCategory,
                  onAddTag: handleAddTag,
                  onRemoveTag: handleRemoveTag,
                }}
              />
            </div>
          </div>
        )}
      </main>

      {/* Minimalist Footer */}
      <footer className="py-4 px-6 border-t border-neutral-200 bg-white text-xs text-neutral-400 flex flex-wrap items-center justify-between gap-2">
        <span>ClipNote 云端剪切板 · 单账号最高保存 {MAX_ITEMS_PER_ACCOUNT} 条记录 · 单条上限 {MAX_CONTENT_LENGTH} 字符</span>
        <span>免邮箱注册 · {MIN_PASSWORD_LENGTH}-{MAX_PASSWORD_LENGTH} 位密码保护 · 输错 {LOGIN_FAILURE_LIMIT} 次暂停 {INITIAL_LOCKOUT_HOURS} 小时，之后每次输错翻倍</span>
      </footer>

      {/* Auth Modal */}
      <AuthModal
        isOpen={isAuthModalOpen}
        canClose={true}
        currentUser={currentUser}
        rememberMe={rememberMe}
        onClose={() => setIsAuthModalOpen(false)}
        onLogin={handleLogin}
        onRegister={handleRegister}
        onLogout={handleLogout}
      />

      {/* Category Manager Modal */}
      <CategoryManagerModal
        isOpen={isCategoryModalOpen}
        categories={categories}
        items={allItems}
        onClose={() => setIsCategoryModalOpen(false)}
        onAddCategory={handleAddCategory}
        onRenameCategory={handleRenameCategory}
        onDeleteCategory={handleDeleteCategory}
      />
    </div>
  );
}
