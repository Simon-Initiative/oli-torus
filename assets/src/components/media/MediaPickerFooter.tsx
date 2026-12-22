import React, { PropsWithChildren, ReactNode, createContext, useState } from 'react';
import { Modal, ModalProps } from 'components/modal/Modal';
import { MediaCurriculumContainer } from 'data/persistence/media';

export const MediaPickerFooterContext = createContext<{
  target: HTMLDivElement | null;
  clearSelection?: () => void;
} | null>(null);

interface FooterProps {
  children: (footer: ReactNode) => ReactNode;
  clearSelection?: () => void;
}

/** Gives the media library a place to render its controls alongside the picker's buttons. */
export const MediaPickerFooter = ({ children, clearSelection }: FooterProps) => {
  const [target, setTarget] = useState<HTMLDivElement | null>(null);

  return (
    <MediaPickerFooterContext.Provider value={{ target, clearSelection }}>
      {children(<div className="flex-1 empty:hidden" ref={setTarget} />)}
    </MediaPickerFooterContext.Provider>
  );
};

/** Enables the curriculum control in a page editor media modal. */
export const CurriculumMediaModal = ({
  clearMediaSelection,
  ...props
}: PropsWithChildren<ModalProps & { clearMediaSelection?: () => void }>) => (
  <MediaPickerFooter clearSelection={clearMediaSelection}>
    {(footer) => <Modal {...props} footerStart={footer} />}
  </MediaPickerFooter>
);

interface FilterProps {
  containers: MediaCurriculumContainer[];
  loadState: 'loading' | 'ready' | 'error';
  selected: number | null;
  onChange: (id: number | null) => void;
  retry: () => void;
}

/** Displays the numbered draft curriculum as a keyboard-accessible picker. */
export const MediaCurriculumFilter = ({
  containers,
  loadState,
  selected,
  onChange,
  retry,
}: FilterProps) => (
  <div className="flex flex-wrap items-center gap-2">
    <label className="mb-0 flex items-center gap-2 font-medium">
      <span>Curriculum</span>
      <select
        className="max-w-xs rounded border border-gray-400 bg-white px-2 py-1 font-normal dark:bg-gray-800"
        disabled={loadState !== 'ready'}
        value={selected ?? ''}
        onChange={(event) =>
          onChange(event.target.value === '' ? null : Number(event.target.value))
        }
      >
        <option value="">All items</option>
        {containers.map((container) => (
          <option key={container.id} value={container.id}>
            {container.level === 2 ? '\u00a0\u00a0\u00a0\u00a0' : ''}
            {container.label}
          </option>
        ))}
      </select>
    </label>
    {loadState === 'loading' && <span role="status">Loading curriculum…</span>}
    {loadState === 'error' && (
      <>
        <span role="status">Could not load curriculum.</span>
        <button type="button" className="underline" onClick={retry}>
          Retry
        </button>
      </>
    )}
  </div>
);
