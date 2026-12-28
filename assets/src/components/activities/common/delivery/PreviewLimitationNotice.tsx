import React, { PropsWithChildren, useEffect, useRef, useState } from 'react';
import { InfoIcon } from 'components/misc/icons/Icons';
import { HtmlTooltip } from 'hooks/html_tooltip';
import { classNames } from 'utils/classNames';
import guid from 'utils/guid';

interface PreviewLimitationNoticeProps {
  contentType: string;
  message: string;
  /** Extra classes for the trigger, e.g. to keep the icon visible on a fixed light surface. */
  triggerClassName?: string;
}

/**
 * Info trigger and tooltip explaining a known author Page Preview limitation.
 *
 * Mirrors the markup of `OliWeb.Components.Delivery.PreviewLimitation` and reuses
 * its `HtmlTooltip` behavior, so React and server-rendered notices look and behave
 * the same. When children are given, the trigger sits at their top-right corner.
 */
export const PreviewLimitationNotice: React.FC<PropsWithChildren<PreviewLimitationNoticeProps>> = ({
  contentType,
  message,
  triggerClassName,
  children,
}) => {
  const rootRef = useRef<HTMLDivElement>(null);
  const [id] = useState(() => `preview-limitation-${guid()}`);

  useEffect(() => {
    const el = rootRef.current;
    if (!el) return;
    HtmlTooltip.mounted.call({ el });
    return () => HtmlTooltip.destroyed.call({ el });
  }, []);

  const trigger = (
    <div data-preview-limitation="react" className="inline-flex shrink-0">
      <div
        ref={rootRef}
        id={id}
        data-tooltip-mode="tooltip"
        data-tooltip-position="bottom"
        data-tooltip-align="center"
        data-tooltip-offset="0"
        className="inline-flex items-center"
      >
        <button
          id={`${id}-trigger`}
          type="button"
          data-tooltip-trigger
          aria-label={`Preview limitation: ${contentType}`}
          aria-describedby={`${id}-content`}
          className={classNames(
            'inline-flex h-6 w-6 items-center justify-center rounded-full text-Text-text-high focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-Fill-Buttons-fill-primary',
            triggerClassName,
          )}
        >
          <InfoIcon />
        </button>
        <div
          id={`${id}-content`}
          data-tooltip-content
          {...{ popover: 'manual' }}
          role="tooltip"
          hidden
          className="fixed z-[9999] min-w-[210px] max-w-[260px] px-4 py-2 text-left text-sm font-normal normal-case leading-6 text-Text-text-high bg-Surface-surface-background border-[0.5px] border-Border-border-default rounded-md shadow-[0px_2px_4px_0px_rgba(0,52,99,0.10)]"
          style={{ inset: 'auto', margin: 0 }}
        >
          {message}
        </div>
      </div>
    </div>
  );

  if (!children) return trigger;

  return (
    <div className="relative pr-8">
      <div className="absolute right-0 top-0">{trigger}</div>
      {children}
    </div>
  );
};
