import type { FilterOptions } from './clipboardLogic';

type HistoryView = Omit<FilterOptions, 'now'>;
type HistoryFilters = Omit<HistoryView, 'page'>;

export const initialHistoryView: HistoryView = {
  categoryTab: 'ALL',
  timelineKey: 'ALL',
  tagFilter: '',
  searchQuery: '',
  page: 1,
  pageSize: 8,
};

export type HistoryAction =
  | { type: 'filter'; filters: Partial<HistoryFilters> }
  | { type: 'page'; page: number }
  | { type: 'reset' }
  | { type: 'authenticate' }
  | { type: 'replaceCategory'; previous: string; category: string };

export function reduceHistoryView(view: HistoryView, action: HistoryAction): HistoryView {
  switch (action.type) {
    case 'filter':
      return { ...view, ...action.filters, page: 1 };
    case 'page':
      return { ...view, page: action.page };
    case 'reset':
      return { ...initialHistoryView, pageSize: view.pageSize };
    case 'authenticate':
      return { ...initialHistoryView, searchQuery: view.searchQuery, pageSize: view.pageSize };
    case 'replaceCategory':
      return view.categoryTab === action.previous ? { ...view, categoryTab: action.category } : view;
  }
}
