import { useRef, useState, type KeyboardEvent } from 'react';
import { AlertCircle, Check, ClipboardPaste, CornerDownLeft, X } from 'lucide-react';
import { MAX_CONTENT_LENGTH, MAX_ITEMS_PER_ACCOUNT } from '../../shared/clipnote';
import type { AddItemInput } from '../utils/clipboardLogic';

export type ComposerSaveResult = { error: string } | { category: string; count: number };

interface Props {
  categories: string[];
  category: string;
  onCategoryChange: (category: string) => void;
  itemCount: number;
  onSave: (input: AddItemInput) => Promise<ComposerSaveResult | undefined>;
}

export function ClipboardComposer({ categories, category, onCategoryChange, itemCount, onSave }: Props) {
  const [composerContent, setComposerContent] = useState('');
  const [composerTagsInput, setComposerTagsInput] = useState('');
  const [composerNotice, setComposerNotice] = useState<{ type: 'error' | 'success'; text: string } | null>(null);
  const composerTextareaRef = useRef<HTMLTextAreaElement>(null);

  const handleCreateEntry = async () => {
    const tags = composerTagsInput.split(/[,，\s]+/).map((tag) => tag.trim()).filter(Boolean);
    const result = await onSave({ content: composerContent, category, tags });
    if (!result) return;
    if ('error' in result) {
      setComposerNotice({ type: 'error', text: result.error });
      return;
    }
    setComposerContent('');
    setComposerTagsInput('');
    setComposerNotice({
      type: 'success',
      text: `已归档至「${result.category}」（共 ${result.count} / ${MAX_ITEMS_PER_ACCOUNT} 条）`,
    });
  };

  const handleComposerKeyDown = (event: KeyboardEvent<HTMLTextAreaElement>) => {
    if (event.key === 'Enter' && !event.shiftKey) {
      event.preventDefault();
      void handleCreateEntry();
    }
  };

  const handlePasteFromSystemClipboard = async () => {
    try {
      const text = await navigator.clipboard.readText();
      if (text) setComposerContent(text.slice(0, MAX_CONTENT_LENGTH));
    } catch {
      setComposerNotice({
        type: 'error',
        text: '请在输入框内直接按 Ctrl+V / Cmd+V 粘贴文本，按回车立即生成记录',
      });
    } finally {
      composerTextareaRef.current?.focus();
    }
  };

  return (
    <section
      aria-label="快速粘贴与新建剪切板条目"
      className="bg-white border border-neutral-200 rounded-lg p-4"
    >
      <div className="flex flex-wrap items-center justify-between gap-2 mb-2.5">
        <label
          htmlFor="clipboard-composer-textarea"
          className="text-xs font-semibold text-neutral-900 flex flex-wrap items-center gap-1.5"
        >
          <span className="whitespace-nowrap shrink-0">快速录入剪切板</span>
          <span className="text-neutral-300" aria-hidden="true">·</span>
          <span className="font-normal text-neutral-500">
            粘贴或输入文本后按 Enter 立即生成历史条目（Shift + Enter 换行）
          </span>
        </label>
        <div className="flex items-center gap-3 text-xs font-mono tabular-nums text-neutral-500">
          <span
            className={
              composerContent.length >= MAX_CONTENT_LENGTH
                ? 'text-red-600 font-semibold'
                : ''
            }
          >
            {composerContent.length} / {MAX_CONTENT_LENGTH} 字符
          </span>
          <span className="text-neutral-300" aria-hidden="true">·</span>
          <span>
            容量 {itemCount} / {MAX_ITEMS_PER_ACCOUNT}
          </span>
        </div>
      </div>

      <textarea
        ref={composerTextareaRef}
        id="clipboard-composer-textarea"
        rows={3}
        maxLength={MAX_CONTENT_LENGTH}
        value={composerContent}
        onChange={(e) => {
          setComposerContent(e.target.value.slice(0, MAX_CONTENT_LENGTH));
          setComposerNotice(null);
        }}
        onKeyDown={handleComposerKeyDown}
        placeholder={`在此处粘贴或输入文本（最长 ${MAX_CONTENT_LENGTH} 个字符），按回车键 (Enter) 立即形成历史条目...`}
        className="w-full p-3 text-sm font-mono bg-neutral-50/70 border border-neutral-200 rounded-md focus:bg-white focus:outline-none focus:border-neutral-900 transition-colors resize-y"
      />

      {/* Composer Options & Submit Row */}
      <div className="mt-3 flex flex-wrap items-center justify-between gap-3">
        <div className="flex flex-wrap items-center gap-3">
          {/* Pre-select Category */}
          <div className="flex items-center gap-1.5 text-xs">
            <label htmlFor="composer-category-select" className="text-neutral-500">
              归属分类:
            </label>
            <select
              id="composer-category-select"
              value={category}
              onChange={(e) => onCategoryChange(e.target.value)}
              className="py-1.5 px-2.5 text-xs font-medium bg-neutral-100 border border-neutral-200 rounded-md text-neutral-800 focus:outline-none focus:border-neutral-900"
            >
              {categories.map((cat) => (
                <option key={cat} value={cat}>
                  {cat}
                </option>
              ))}
            </select>
          </div>

          {/* Optional Initial Tags */}
          <div className="flex items-center gap-1.5 text-xs">
            <label htmlFor="composer-tags-input" className="text-neutral-500">
              标签:
            </label>
            <input
              id="composer-tags-input"
              type="text"
              value={composerTagsInput}
              onChange={(e) => setComposerTagsInput(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === 'Enter') {
                  e.preventDefault();
                  handleCreateEntry();
                }
              }}
              placeholder="如 react, 命令（可选）"
              className="w-40 py-1.5 px-2.5 text-xs bg-white border border-neutral-200 rounded-md focus:outline-none focus:border-neutral-900"
            />
          </div>
        </div>

        <div className="flex items-center gap-2 shrink-0">
          <button
            type="button"
            onClick={handlePasteFromSystemClipboard}
            className="py-2 px-3 text-xs font-medium text-neutral-700 bg-neutral-100 hover:bg-neutral-200 rounded-md transition-colors inline-flex items-center gap-1.5 whitespace-nowrap shrink-0"
          >
            <ClipboardPaste className="w-3.5 h-3.5" />
            <span>读取剪贴板</span>
          </button>
          <button
            type="button"
            onClick={() => handleCreateEntry()}
            className="py-2 px-4 text-xs font-medium text-white bg-neutral-900 hover:bg-neutral-800 rounded-md transition-colors inline-flex items-center gap-1.5 whitespace-nowrap shrink-0"
          >
            <CornerDownLeft className="w-3.5 h-3.5" />
            <span>回车保存条目</span>
          </button>
        </div>
      </div>

      {/* Inline Composer Notice */}
      {composerNotice && (
        <div
          role={composerNotice.type === 'error' ? 'alert' : 'status'}
          className={`mt-2.5 pt-2.5 border-t border-neutral-100 flex items-center justify-between text-xs ${
            composerNotice.type === 'error' ? 'text-red-600' : 'text-emerald-700'
          }`}
        >
          <div className="flex items-center gap-1.5">
            {composerNotice.type === 'error' ? (
              <AlertCircle className="w-3.5 h-3.5 shrink-0" />
            ) : (
              <Check className="w-3.5 h-3.5 shrink-0" />
            )}
            <span>{composerNotice.text}</span>
          </div>
          <button
            type="button"
            onClick={() => setComposerNotice(null)}
            aria-label="关闭提示"
            className="text-neutral-400 hover:text-neutral-700"
          >
            <X className="w-3.5 h-3.5" />
          </button>
        </div>
      )}
    </section>
  );
}
