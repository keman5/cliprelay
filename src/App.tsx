import { useReducer, useState } from 'react';
import {
  Search,
  Trash2,
  FolderKanban,
  X,
  ChevronLeft,
  ChevronRight,
} from 'lucide-react';
import {
  addClipboardItem,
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
  filterAndPaginateItems,
} from './utils/clipboardLogic';
import { ClipboardComposer, type ComposerSaveResult } from './components/ClipboardComposer';
import { TimelineSidebar } from './components/TimelineSidebar';
import { ClipboardItemRow } from './components/ClipboardItemRow';
import { AuthModal } from './components/AuthModal';
import { CategoryManagerModal } from './components/CategoryManagerModal';

import { DEFAULT_CATEGORY, INITIAL_LOCKOUT_HOURS, LOGIN_FAILURE_LIMIT, MAX_CONTENT_LENGTH, MAX_ITEMS_PER_ACCOUNT, MAX_PASSWORD_LENGTH, MIN_PASSWORD_LENGTH, type AuthMode, type ClipboardItem, type UserAccount, type ValidationResult } from '../shared/clipnote';
import { initialHistoryView, reduceHistoryView } from './utils/historyView';
import { useWorkspace } from './utils/useWorkspace';

export default function App() {
  const { session, loading, saving, networkError, authenticate, logout, editAccount } = useWorkspace();
  const currentUser = session?.account ?? null;
  const rememberMe = session?.remember ?? false;

  const [preferredComposerCategory, setComposerCategory] = useState(DEFAULT_CATEGORY);
  const [composerSession, setComposerSession] = useState(0);

  const [history, dispatchHistory] = useReducer(reduceHistoryView, initialHistoryView);
  const { categoryTab, timelineKey, tagFilter, searchQuery, pageSize, clearScope } = history;

  // UI Modals & Confirmation state
  const [isAuthModalOpen, setIsAuthModalOpen] = useState<boolean>(false);
  const [isCategoryModalOpen, setIsCategoryModalOpen] = useState<boolean>(false);
  const [copiedId, setCopiedId] = useState<string | null>(null);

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

  // Copy Item Handler
  const handleCopyItem = async (item: ClipboardItem) => {
    try {
      await navigator.clipboard.writeText(item.content);
    } catch {
      // Fallback copy via temporary textarea
      const temp = document.createElement('textarea');
      temp.value = item.content;
      temp.style.position = 'fixed';
      temp.style.opacity = '0';
      document.body.appendChild(temp);
      temp.select();
      document.execCommand('copy');
      document.body.removeChild(temp);
    }
    setCopiedId(item.id);
    setTimeout(() => {
      setCopiedId((prev) => (prev === item.id ? null : prev));
    }, 1800);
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

  const handleAddTag = (itemId: string, tag: string) => editAccount((account) => addTagToItem(account, itemId, tag));
  const handleRemoveTag = (itemId: string, tag: string) => editAccount((account) => removeTagFromItem(account, itemId, tag));
  const handleChangeItemCategory = (itemId: string, category: string) => editAccount((account) => updateItemCategory(account, itemId, category));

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
  const composerCategory = categories.includes(preferredComposerCategory) ? preferredComposerCategory : DEFAULT_CATEGORY;
  const timelineBuckets = buildTimelineBuckets(allItems);
  const favoriteCount = allItems.filter((it) => it.favorite).length;

  const paginated = filterAndPaginateItems(allItems, history);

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

              {/* Category Tabs & Filter / Action Toolbar */}
              <section
                aria-label="分类切换与筛选工具栏"
                className="bg-white border border-neutral-200 rounded-lg"
              >
                {/* Category Tabs Row */}
                <div className="flex items-center justify-between gap-4 px-4 pt-3 pb-2.5 border-b border-neutral-200 overflow-x-auto">
                  <div
                    role="tablist"
                    aria-label="剪切板分类切换"
                    className="flex items-center gap-1.5"
                  >
                    <button
                      type="button"
                      role="tab"
                      aria-selected={categoryTab === 'ALL'}
                      onClick={() => {
                        dispatchHistory({ type: 'filter', filters: { categoryTab: 'ALL' } });
                      }}
                      className={`py-1.5 px-3 text-xs font-medium rounded-md transition-colors whitespace-nowrap shrink-0 ${
                        categoryTab === 'ALL'
                          ? 'bg-neutral-900 text-white'
                          : 'text-neutral-600 hover:text-neutral-900 hover:bg-neutral-100'
                      }`}
                    >
                      全部 ({allItems.length})
                    </button>

                    <button
                      type="button"
                      role="tab"
                      aria-selected={categoryTab === 'FAVORITES'}
                      onClick={() => {
                        dispatchHistory({ type: 'filter', filters: { categoryTab: 'FAVORITES' } });
                      }}
                      className={`py-1.5 px-3 text-xs font-medium rounded-md transition-colors whitespace-nowrap shrink-0 ${
                        categoryTab === 'FAVORITES'
                          ? 'bg-neutral-900 text-white'
                          : 'text-neutral-600 hover:text-neutral-900 hover:bg-neutral-100'
                      }`}
                    >
                      收藏 ({favoriteCount})
                    </button>

                    {categories.map((cat) => {
                      const count = allItems.filter((it) => it.category === cat).length;
                      const isActive = categoryTab === cat;
                      return (
                        <button
                          key={cat}
                          type="button"
                          role="tab"
                          aria-selected={isActive}
                          onClick={() => {
                            dispatchHistory({ type: 'filter', filters: { categoryTab: cat } });
                          }}
                          className={`py-1.5 px-3 text-xs font-medium rounded-md transition-colors whitespace-nowrap shrink-0 ${
                            isActive
                              ? 'bg-neutral-900 text-white'
                              : 'text-neutral-600 hover:text-neutral-900 hover:bg-neutral-100'
                          }`}
                        >
                          {cat} ({count})
                        </button>
                      );
                    })}
                  </div>

                  <button
                    type="button"
                    onClick={() => setIsCategoryModalOpen(true)}
                    className="py-1.5 px-2.5 text-xs font-medium text-neutral-600 hover:text-neutral-900 hover:bg-neutral-100 rounded-md transition-colors inline-flex items-center gap-1 whitespace-nowrap shrink-0"
                  >
                    <FolderKanban className="w-3.5 h-3.5" />
                    <span>分类管理</span>
                  </button>
                </div>

                {/* Search, Active Filters & Clear All Row */}
                <div className="px-4 py-2.5 bg-neutral-50/50 border-b border-neutral-200 flex flex-wrap items-center justify-between gap-3">
                  <div className="flex flex-wrap items-center gap-3 flex-1 min-w-[220px]">
                    <div className="relative flex-1 max-w-xs">
                      <Search className="w-3.5 h-3.5 text-neutral-400 absolute left-2.5 top-1/2 -translate-y-1/2 pointer-events-none" />
                      <label htmlFor="clipboard-search-input" className="sr-only">
                        搜索剪切板内容或标签
                      </label>
                      <input
                        id="clipboard-search-input"
                        type="search"
                        value={searchQuery}
                        onChange={(e) => {
                          dispatchHistory({ type: 'filter', filters: { searchQuery: e.target.value } });
                        }}
                        placeholder="搜索内容、分类或 #标签..."
                        className="w-full pl-8 pr-3 py-1.5 text-xs bg-white border border-neutral-200 rounded-md focus:outline-none focus:border-neutral-900"
                      />
                    </div>

                    {/* Active Timeline or Tag Filter Clear Controls */}
                    {timelineKey !== 'ALL' && (
                      <button
                        type="button"
                        onClick={() => {
                          dispatchHistory({ type: 'filter', filters: { timelineKey: 'ALL' } });
                        }}
                        className="text-xs text-neutral-700 hover:text-neutral-950 inline-flex items-center gap-1 underline underline-offset-4 whitespace-nowrap"
                      >
                        <span>
                          时间筛选:{' '}
                          {timelineBuckets.find((b) => b.key === timelineKey)?.label || timelineKey}
                        </span>
                        <X className="w-3 h-3" />
                      </button>
                    )}

                    {tagFilter && (
                      <button
                        type="button"
                        onClick={() => {
                          dispatchHistory({ type: 'filter', filters: { tagFilter: '' } });
                        }}
                        className="text-xs font-mono text-neutral-700 hover:text-neutral-950 inline-flex items-center gap-1 underline underline-offset-4 whitespace-nowrap"
                      >
                        <span>标签: #{tagFilter}</span>
                        <X className="w-3 h-3" />
                      </button>
                    )}
                  </div>

                  {/* Clear All Controls */}
                  <div className="flex items-center gap-2 shrink-0">
                    <span className="text-xs text-neutral-500 font-mono tabular-nums">
                      筛选结果 {paginated.totalFiltered} 条
                    </span>
                    {allItems.length > 0 && (
                      <>
                        <span className="text-neutral-300" aria-hidden="true">·</span>
                        {clearScope !== null ? (
                          <div className="inline-flex items-center gap-1.5">
                            <span className="text-xs text-red-600 font-medium">
                              {clearScope === 'ALL'
                                ? '确定清空全部记录？'
                                : clearScope === 'FAVORITES'
                                  ? '确定清空收藏记录？'
                                  : '确定清空当前分类？'}
                            </span>
                            <button
                              type="button"
                              onClick={handleClearAllConfirmed}
                              className="py-1 px-2.5 text-xs font-medium text-white bg-red-600 hover:bg-red-700 rounded transition-colors whitespace-nowrap"
                            >
                              确认清空
                            </button>
                            <button
                              type="button"
                              onClick={() => dispatchHistory({ type: 'cancelClear' })}
                              className="py-1 px-2 text-xs text-neutral-600 hover:bg-neutral-200 rounded transition-colors whitespace-nowrap"
                            >
                              取消
                            </button>
                          </div>
                        ) : (
                          <button
                            type="button"
                            onClick={() => dispatchHistory({ type: 'requestClear' })}
                            className="py-1 px-2.5 text-xs font-medium text-neutral-600 hover:text-red-600 hover:bg-red-50 rounded transition-colors inline-flex items-center gap-1 whitespace-nowrap shrink-0"
                          >
                            <Trash2 className="w-3.5 h-3.5" />
                            <span>全部清空</span>
                          </button>
                        )}
                      </>
                    )}
                  </div>
                </div>

                {/* Clipboard Entries List */}
                {paginated.pageItems.length > 0 ? (
                  <div className="divide-y divide-neutral-200">
                    {paginated.pageItems.map((item) => (
                      <ClipboardItemRow
                        key={item.id}
                        item={item}
                        categories={categories}
                        copiedId={copiedId}
                        activeTagFilter={tagFilter}
                        onCopy={handleCopyItem}
                        onToggleFavorite={handleToggleFavorite}
                        onDelete={handleDeleteItem}
                        onChangeCategory={handleChangeItemCategory}
                        onAddTag={handleAddTag}
                        onRemoveTag={handleRemoveTag}
                        onSelectTagFilter={(t) => {
                          dispatchHistory({ type: 'filter', filters: { tagFilter: t } });
                        }}
                      />
                    ))}
                  </div>
                ) : (
                  <div className="py-14 px-6 text-center space-y-3">
                    <p className="text-sm font-medium text-neutral-700">
                      当前视图下暂无剪切板历史记录
                    </p>
                    <p className="text-xs text-neutral-500 max-w-md mx-auto">
                      在上方输入框中粘贴文本并按回车键 (Enter) 即可立即生成条目，支持点击直接复制、添加标签、分类管理与收藏。
                    </p>
                    {(categoryTab !== 'ALL' ||
                      timelineKey !== 'ALL' ||
                      tagFilter !== '' ||
                      searchQuery !== '') && (
                      <button
                        type="button"
                        onClick={() => {
                          dispatchHistory({ type: 'reset' });
                        }}
                        className="py-1.5 px-3.5 text-xs font-medium text-neutral-900 bg-neutral-100 hover:bg-neutral-200 rounded-md transition-colors"
                      >
                        重置全部筛选条件
                      </button>
                    )}
                  </div>
                )}

                {/* Pagination Footer */}
                <div className="px-5 py-3 border-t border-neutral-200 bg-neutral-50/40 flex flex-wrap items-center justify-between gap-4 text-xs text-neutral-600">
                  <div className="flex items-center gap-3 font-mono tabular-nums">
                    <span>
                      共 {paginated.totalFiltered} 条记录 · 第 {paginated.currentPage} /{' '}
                      {paginated.totalPages} 页
                    </span>
                    <span className="text-neutral-300" aria-hidden="true">·</span>
                    <label htmlFor="page-size-select" className="sr-only">
                      每页显示条数
                    </label>
                    <select
                      id="page-size-select"
                      value={pageSize}
                      onChange={(e) => {
                        dispatchHistory({ type: 'filter', filters: { pageSize: Number(e.target.value) } });
                      }}
                      className="bg-white border border-neutral-200 rounded px-2 py-1 text-xs font-mono tabular-nums focus:outline-none focus:border-neutral-900"
                    >
                      <option value={5}>5 条/页</option>
                      <option value={8}>8 条/页</option>
                      <option value={15}>15 条/页</option>
                      <option value={30}>30 条/页</option>
                    </select>
                  </div>

                  {/* Page Controls */}
                  <div className="flex items-center gap-1 font-mono tabular-nums">
                    <button
                      type="button"
                      disabled={paginated.currentPage <= 1}
                      onClick={() => dispatchHistory({ type: 'page', page: paginated.currentPage - 1 })}
                      aria-label="上一页"
                      className="py-1 px-2.5 border border-neutral-200 bg-white rounded hover:bg-neutral-100 disabled:opacity-40 disabled:pointer-events-none inline-flex items-center gap-1 transition-colors whitespace-nowrap"
                    >
                      <ChevronLeft className="w-3.5 h-3.5" />
                      <span>上一页</span>
                    </button>

                    {Array.from({ length: paginated.totalPages }, (_, i) => i + 1)
                      .slice(
                        Math.max(0, paginated.currentPage - 3),
                        Math.min(paginated.totalPages, paginated.currentPage + 2)
                      )
                      .map((pageNum) => (
                        <button
                          key={pageNum}
                          type="button"
                          onClick={() => dispatchHistory({ type: 'page', page: pageNum })}
                          aria-label={`第 ${pageNum} 页`}
                          aria-current={pageNum === paginated.currentPage ? 'page' : undefined}
                          className={`py-1 px-2.5 rounded border transition-colors ${
                            pageNum === paginated.currentPage
                              ? 'bg-neutral-900 text-white border-neutral-900 font-semibold'
                              : 'bg-white text-neutral-700 border-neutral-200 hover:bg-neutral-100'
                          }`}
                        >
                          {pageNum}
                        </button>
                      ))}

                    <button
                      type="button"
                      disabled={paginated.currentPage >= paginated.totalPages}
                      onClick={() =>
                        dispatchHistory({ type: 'page', page: paginated.currentPage + 1 })
                      }
                      aria-label="下一页"
                      className="py-1 px-2.5 border border-neutral-200 bg-white rounded hover:bg-neutral-100 disabled:opacity-40 disabled:pointer-events-none inline-flex items-center gap-1 transition-colors whitespace-nowrap"
                    >
                      <span>下一页</span>
                      <ChevronRight className="w-3.5 h-3.5" />
                    </button>
                  </div>
                </div>
              </section>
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
