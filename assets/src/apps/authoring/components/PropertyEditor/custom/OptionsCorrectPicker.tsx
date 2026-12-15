import React, { useCallback } from 'react';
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
  const needRich = optionLabelsNeedRichDropdown(options);

  if (needRich) {
    return (
      <div className="d-flex justify-content-between flex-column" onBlur={() => onBlur(id, value)}>
        <div className="form-label">{label}</div>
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
      <div className="form-label">{label}</div>
      <select
        onChange={onSelect}
        onBlur={() => onBlur(id, value)}
        className="form-control form-select"
        value={value === undefined ? -1 : value}
      >
        {options.map((option: string, index: number) => (
          <option value={index + 1} key={index}>
            {htmlToPlainText(option)}
          </option>
        ))}
      </select>
    </div>
  );
};
