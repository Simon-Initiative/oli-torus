import React, { useCallback, useMemo } from 'react';
import { useSelector } from 'react-redux';
import { DropdownRichSelect } from '../../../../../components/parts/janus-dropdown/DropdownRichSelect';
import {
  htmlToPlainText,
  optionLabelsNeedRichDropdown,
} from '../../../../../utils/richOptionLabel';
import { selectCurrentActivityTree } from '../../../../delivery/store/features/groups/selectors/deck';
import { selectCurrentSelection } from '../../../store/parts/slice';

interface CorrectOptionProps {
  label: string;
  id: string;
  value: number;
  onChange: (value: number) => void;
  onBlur: (id: string, value: number) => void;
}

const getPartDef = (currentActivityTree: any, currentPartSelection: any) => {
  try {
    let partDef;
    for (let i = 0; i < currentActivityTree.length; i++) {
      const activity = currentActivityTree[i];
      partDef = activity.content?.partsLayout.find((part: any) => part.id === currentPartSelection);
      if (partDef) {
        break;
      }
    }
    return partDef;
  } catch (e) {
    console.log(e);
    return null;
  }
};

export const OptionsCorrectPicker: React.FC<CorrectOptionProps> = ({
  onChange,
  value,
  label,
  onBlur,
  id,
}) => {
  const currentPartSelection = useSelector(selectCurrentSelection);
  const activityTree = useSelector(selectCurrentActivityTree);
  const part = getPartDef(activityTree, currentPartSelection);

  // TODO - make this widget more generic, right now it's very tied to dropdowns.
  const options = part?.custom?.optionLabels || ['Option 1', 'Option 2'];

  const onSelect = useCallback(
    (e) => {
      const newVal = parseInt(e.currentTarget.value, 10);
      onChange(newVal);
    },
    [onChange],
  );

  // A native <select> cannot render markup, so options with rich formatting (sup/sub/bold/italic)
  // use the same custom control as the dropdown part itself.
  const needRich = useMemo(() => optionLabelsNeedRichDropdown(options), [options]);
  const plainOptions = useMemo(() => options.map((o: string) => htmlToPlainText(o)), [options]);

  // The toggle's id is derived from the id prop below; the label points at it so the control is
  // announced as "<label>" (not just as the selected option).
  const controlId = `${id}-correct-answer-select`;

  if (needRich) {
    return (
      <div
        className="d-flex justify-content-between flex-column"
        onBlur={(e) => {
          // Only report a blur when focus actually leaves the whole widget.
          if (!e.currentTarget.contains(e.relatedTarget as Node | null)) {
            onBlur(id, value);
          }
        }}
      >
        <label className="form-label" htmlFor={controlId}>
          {label}
        </label>
        {/* The menu is absolutely positioned: give it a positioned ancestor of its own so it opens
            directly under the toggle instead of being placed relative to a distant container. */}
        <div data-testid="correct-answer-rich-anchor" style={{ position: 'relative' }}>
          <DropdownRichSelect
            id={`${id}-correct-answer`}
            optionLabels={options}
            selectedIndex={value === undefined ? -1 : value}
            disabled={false}
            onChange={onChange}
          />
        </div>
      </div>
    );
  }

  return (
    <div className="d-flex justify-content-between flex-column">
      <label className="form-label" htmlFor={controlId}>
        {label}
      </label>
      <select
        id={controlId}
        onChange={onSelect}
        onBlur={() => onBlur(id, value)}
        className="form-control form-select"
        value={value === undefined ? -1 : value}
      >
        {plainOptions.map((option: string, index: number) => (
          <option value={index + 1} key={index}>
            {option}
          </option>
        ))}
      </select>
    </div>
  );
};
