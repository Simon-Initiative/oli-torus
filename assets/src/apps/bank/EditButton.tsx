import React from 'react';
import { buttonShapeClasses } from 'components/design_tokens/primitives/Button';
import { CheckIcon, LockIcon } from 'components/misc/icons/Icons';
import { classNames } from 'utils/classNames';

export type EditButtonProps = {
  title: string;
  editMode: boolean;
  onChangeEditMode: (state: boolean) => void;
};

// Bank-only treatments of the secondary button: orange Edit (Figma 534:14467) and
// green Done (Figma 554:15010).
const ORANGE_CLASSES =
  'border border-Fill-Accent-fill-accent-orange-bold bg-Surface-surface-background text-Text-text-accent-orange hover:bg-Fill-Accent-fill-accent-orange';
const GREEN_CLASSES =
  'border border-Fill-Accent-fill-accent-green-bold bg-Surface-surface-background text-Text-text-accent-green hover:bg-Surface-surface-secondary-hover';

export const EditButton = (props: EditButtonProps) => {
  const { title, editMode, onChangeEditMode } = props;

  return (
    <button
      onClick={() => onChangeEditMode(!editMode)}
      type="button"
      aria-label={editMode ? `Done editing ${title}` : `Edit ${title}`}
      className={classNames(
        buttonShapeClasses('secondary'),
        editMode ? GREEN_CLASSES : ORANGE_CLASSES,
      )}
    >
      <span className="inline-flex shrink-0" aria-hidden="true">
        {editMode ? <CheckIcon /> : <LockIcon />}
      </span>
      {editMode ? 'Done' : 'Edit'}
    </button>
  );
};
