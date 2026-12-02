import type { FilterOptions } from './clipboardLogic';

type HistoryFilters = Omit<FilterOptions, 'now' | 'page'>;
export type HistoryView = HistoryFilters & { page: number; clearScope: string | null };

export const initialHistoryView: HistoryView = {
  categoryTab: 'ALL',
  timelineKey: 'ALL',
  tagFilter: '',
  searchQuery: '',
  page: 1,
  pageSize: 8,
  clearScope: null,
};

export type HistoryAction =
  | { type: 'filter'; filters: Partial<HistoryFilters> }
  | { type: 'page'; page: number }
  | { type: 'reset' }
  | { type: 'authenticate' }
  | { type: 'requestClear' }
  | { type: 'cancelClear' }
  | { type: 'replaceCategory'; previous: string; category: string };

export function reduceHistoryView(view: HistoryView, action: HistoryAction): HistoryView {
  switch (action.type) {
    case 'filter': {
      const updated = { ...view, ...action.filters, page: 1 };
      if (updated.categoryTab !== view.categoryTab) updated.clearScope = null;
      return updated;
    }
    case 'page':
      return { ...view, page: action.page };
    case 'reset':
      return { ...initialHistoryView, pageSize: view.pageSize };
    case 'authenticate':
      return { ...initialHistoryView, searchQuery: view.searchQuery, pageSize: view.pageSize };
    case 'requestClear':
      return { ...view, clearScope: view.categoryTab };
    case 'cancelClear':
      return { ...view, clearScope: null };
    case 'replaceCategory':
      return view.categoryTab === action.previous
        ? { ...view, categoryTab: action.category, clearScope: null }
        : view;
  }
}
