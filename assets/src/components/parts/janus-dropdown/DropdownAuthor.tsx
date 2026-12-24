import React, { CSSProperties, useEffect, useMemo } from 'react';
import { AuthorPartComponentProps } from 'components/parts/types/parts';
import {
  htmlToPlainText,
  optionLabelsNeedRichDropdown,
  sanitizeRichLabelHtml,
} from '../../../utils/richOptionLabel';
import { DropdownRichSelect } from './DropdownRichSelect';
import { DropdownModel } from './schema';

const DropdownAuthor: React.FC<AuthorPartComponentProps<DropdownModel>> = (props) => {
  const { id, model } = props;

  const { width, showLabel, label, prompt, optionLabels } = model;
  const styles: CSSProperties = {
    width,
    position: 'relative',
    display: 'inline-flex',
    flexDirection: 'column',
    gap: '4px',
  };
  const dropDownStyle: CSSProperties = {
    width: '100%',
    height: 'auto',
    cursor: 'move',
  };
  useEffect(() => {
    // all activities *must* emit onReady
    props.onReady({ id: `${props.id}` });
  }, []);
  // Derived only from the prompt/options, so don't re-sanitize on every canvas re-render.
  const needRich = useMemo(() => optionLabelsNeedRichDropdown(optionLabels), [optionLabels]);
  const plainPrompt = useMemo(() => htmlToPlainText(prompt || ''), [prompt]);
  const plainOptionLabels = useMemo(
    () => (optionLabels || []).map((l) => htmlToPlainText(l)),
    [optionLabels],
  );
  const dropdownOptions = () => {
    // use explicit Array() since we're using Elements
    const options = [];

    if (prompt) {
      // If a prompt exists and the selectedIndex is not set or is set to -1, set prompt as disabled first option.
      options.push(
        <option key="-1" value="-1" style={{ display: 'none' }}>
          {plainPrompt}
        </option>,
      );
    }
    for (let i = 0; i < plainOptionLabels.length; i++) {
      options.push(
        <option key={i + 1} value={i + 1}>
          {plainOptionLabels[i]}
        </option>,
      );
    }
    return options;
  };
  // A native <select> cannot render markup, so rich labels (sup/sub/bold/italic) use the same
  // custom control as delivery. On the authoring canvas it is read-only and never opens.
  // Same closed-state text as the native select: the prompt when there is one, else the first option.
  const hasPrompt = Boolean(plainPrompt);
  const closedSelectedIndex = hasPrompt || !optionLabels?.length ? -1 : 1;
  const labelHtml = { __html: showLabel && label ? sanitizeRichLabelHtml(label) : '' };
  return (
    <div data-janus-type={tagName} className="dropdown-input" style={styles}>
      {needRich ? (
        // The read-only rich preview is not a labelable control, so there is nothing to link to.
        <div
          className="janus-dropdown-label"
          style={{ cursor: 'default' }}
          dangerouslySetInnerHTML={labelHtml}
        />
      ) : (
        <label htmlFor={`${id}-select`} dangerouslySetInnerHTML={labelHtml} />
      )}
      {needRich ? (
        <DropdownRichSelect
          id={id}
          prompt={prompt}
          optionLabels={optionLabels || []}
          selectedIndex={closedSelectedIndex}
          disabled={false}
          readOnly
          onChange={() => undefined}
          style={{ cursor: 'move' }}
        />
      ) : (
        <select
          style={dropDownStyle}
          id={`${id}-select`}
          defaultValue="-1"
          className={'dropdown '}
          onMouseDown={(e) => {
            e.preventDefault();
          }}
        >
          {dropdownOptions()}
        </select>
      )}
    </div>
  );
};

export const tagName = 'janus-dropdown';

export default DropdownAuthor;
