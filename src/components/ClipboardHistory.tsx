import { useState, type ComponentProps, type Dispatch } from 'react';
import { ChevronLeft, ChevronRight, FolderKanban, Search, Trash2, X } from 'lucide-react';
import type { ClipboardItem } from '../../shared/clipnote';
import { filterAndPaginateItems, type TimelineBucket } from '../utils/clipboardLogic';
import type { HistoryAction, HistoryView } from '../utils/historyView';
import { ClipboardItemRow } from './ClipboardItemRow';

interface Props {
  allItems: ClipboardItem[];
  categories: string[];
  favoriteCount: number;
  timelineBuckets: TimelineBucket[];
  history: HistoryView;
  dispatchHistory: Dispatch<HistoryAction>;
  onManageCategories: () => void;
  onClear: () => void;
  itemActions: Pick<ComponentProps<typeof ClipboardItemRow>,
    'onToggleFavorite' | 'onDelete' | 'onChangeCategory' | 'onAddTag' | 'onRemoveTag'>;
}

export function ClipboardHistory({
  allItems,
  categories,
  favoriteCount,
  timelineBuckets,
  history,
  dispatchHistory,
  onManageCategories,
  onClear,
  itemActions,
}: Props) {
  const { categoryTab, timelineKey, tagFilter, searchQuery, pageSize, clearScope } = history;
  const paginated = filterAndPaginateItems(allItems, history);
  const [copiedId, setCopiedId] = useState<string | null>(null);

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

  return (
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
          onClick={() => onManageCategories()}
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
                    onClick={onClear}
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
              onToggleFavorite={itemActions.onToggleFavorite}
              onDelete={itemActions.onDelete}
              onChangeCategory={itemActions.onChangeCategory}
              onAddTag={itemActions.onAddTag}
              onRemoveTag={itemActions.onRemoveTag}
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
  );
}
