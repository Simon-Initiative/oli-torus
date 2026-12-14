import React from 'react';
import { fireEvent, render, screen } from '@testing-library/react';
import {
  ActivityEditorProps,
  InlineActivityEditor,
} from 'components/activity/InlineActivityEditor';
import { EditButton } from 'apps/bank/EditButton';

jest.mock('components/resource/objectives/ActivityLOs', () => ({ ActivityLOs: () => null }));
jest.mock('components/resource/Tags', () => ({ Tags: () => null }));

const props = (overrides: Partial<ActivityEditorProps> = {}): ActivityEditorProps => ({
  activityId: 42,
  activitySlug: 'question_slug',
  authoringElement: 'test-authoring-element',
  friendlyName: 'Multiple Choice',
  description: '',
  typeSlug: 'oli_multiple_choice',
  title: 'Photosynthesis',
  model: { authoring: { parts: [] } } as any,
  objectives: {},
  tags: [],
  optionalContentTypes: { ecl: false, triggers: false },
  variables: {},
  editMode: false,
  projectSlug: 'my_project',
  revisionHistoryLink: false,
  allObjectives: [],
  allTags: [],
  banked: true,
  canRemove: true,
  contentBreaksExist: false,
  onEdit: jest.fn(),
  onPostUndoable: jest.fn(),
  onRegisterNewObjective: jest.fn(),
  onRegisterNewTag: jest.fn(),
  onRemove: jest.fn(),
  onDuplicate: jest.fn(),
  ...overrides,
});

describe('bank question toolbar', () => {
  it('keeps Edit title and Delete disabled outside edit mode', () => {
    render(<InlineActivityEditor {...props()} />);

    expect(screen.getByRole('button', { name: 'Edit title of Photosynthesis' })).toBeDisabled();
    expect(screen.getByRole('button', { name: 'Delete Photosynthesis' })).toBeDisabled();
  });

  it('renders the title with medium weight', () => {
    render(<InlineActivityEditor {...props()} />);

    expect(screen.getByText('Photosynthesis')).toHaveStyle({ fontWeight: '500' });
  });

  it('saves an edited title through onEdit', () => {
    const onEdit = jest.fn();
    render(<InlineActivityEditor {...props({ editMode: true, onEdit })} />);

    fireEvent.click(screen.getByRole('button', { name: 'Edit title of Photosynthesis' }));
    fireEvent.change(screen.getByRole('textbox'), { target: { value: 'Respiration' } });
    fireEvent.click(screen.getByRole('button', { name: 'Save' }));

    expect(onEdit).toHaveBeenCalledWith(expect.objectContaining({ title: 'Respiration' }));
  });

  it('discards an edited title on Cancel', () => {
    const onEdit = jest.fn();
    render(<InlineActivityEditor {...props({ editMode: true, onEdit })} />);

    fireEvent.click(screen.getByRole('button', { name: 'Edit title of Photosynthesis' }));
    fireEvent.change(screen.getByRole('textbox'), { target: { value: 'Respiration' } });
    fireEvent.click(screen.getByRole('button', { name: 'Cancel' }));

    expect(onEdit).not.toHaveBeenCalled();
    expect(screen.getByText('Photosynthesis')).toBeInTheDocument();
  });

  it('copies and deletes through the existing handlers', () => {
    const onDuplicate = jest.fn();
    const onRemove = jest.fn();
    render(<InlineActivityEditor {...props({ editMode: true, onDuplicate, onRemove })} />);

    fireEvent.click(screen.getByRole('button', { name: 'Copy Photosynthesis' }));
    fireEvent.click(screen.getByRole('button', { name: 'Delete Photosynthesis' }));

    expect(onDuplicate).toHaveBeenCalledTimes(1);
    expect(onRemove).toHaveBeenCalledTimes(1);
  });

  it('keeps Delete disabled when the question cannot be removed', () => {
    render(<InlineActivityEditor {...props({ editMode: true, canRemove: false })} />);

    expect(screen.getByRole('button', { name: 'Delete Photosynthesis' })).toBeDisabled();
  });

  it('shows the revision history link only when allowed', () => {
    const { rerender } = render(<InlineActivityEditor {...props()} />);

    expect(
      screen.queryByRole('link', { name: 'View revision history of Photosynthesis' }),
    ).toBeNull();

    rerender(<InlineActivityEditor {...props({ revisionHistoryLink: true })} />);

    expect(
      screen.getByRole('link', { name: 'View revision history of Photosynthesis' }),
    ).toHaveAttribute(
      'href',
      '/workspaces/course_author/my_project/curriculum/question_slug/history',
    );
  });

  it('renders custom toolbar items between revision history and Copy', () => {
    render(
      <InlineActivityEditor
        {...props({
          revisionHistoryLink: true,
          customToolbarItems: <button type="button">Custom</button>,
        })}
      />,
    );

    const names = screen
      .getAllByRole(/button|link/)
      .map((element) => element.getAttribute('aria-label') ?? element.textContent?.trim());

    expect(names).toEqual([
      'Edit title of Photosynthesis',
      'View revision history of Photosynthesis',
      'Custom',
      'Copy Photosynthesis',
      'Delete Photosynthesis',
    ]);
  });
});

describe('non-bank activity toolbar', () => {
  it('keeps the existing page editor markup', () => {
    const { container } = render(
      <InlineActivityEditor {...props({ banked: false, editMode: true })} />,
    );

    expect(screen.getByRole('button', { name: 'Edit Title' })).toHaveClass(
      'btn',
      'btn-link',
      'btn-sm',
    );
    expect(screen.getByRole('button', { name: 'delete' })).toBeInTheDocument();
    expect(screen.getByTitle('Duplicate this question')).toHaveClass('btn', 'btn-link');
    expect(container.querySelector('.fa-clone')).not.toBeNull();
    expect(screen.queryByRole('button', { name: 'Copy Photosynthesis' })).toBeNull();
    expect(screen.getByText('Photosynthesis')).toHaveStyle({ fontWeight: 'normal' });
  });
});

describe('EditButton', () => {
  it('toggles edit mode from the locked state', () => {
    const onChangeEditMode = jest.fn();
    render(
      <EditButton title="Photosynthesis" editMode={false} onChangeEditMode={onChangeEditMode} />,
    );

    fireEvent.click(screen.getByRole('button', { name: 'Edit Photosynthesis' }));

    expect(onChangeEditMode).toHaveBeenCalledWith(true);
  });

  it('releases edit mode with Done', () => {
    const onChangeEditMode = jest.fn();
    render(
      <EditButton title="Photosynthesis" editMode={true} onChangeEditMode={onChangeEditMode} />,
    );

    const done = screen.getByRole('button', { name: 'Done editing Photosynthesis' });
    expect(done).toHaveClass(
      'border-Fill-Accent-fill-accent-green-bold',
      'text-Text-text-accent-green',
    );
    fireEvent.click(done);

    expect(onChangeEditMode).toHaveBeenCalledWith(false);
  });

  it('keeps focus on custom toolbar items across rerenders', () => {
    const { rerender } = render(
      <InlineActivityEditor
        {...props({ customToolbarItems: <button type="button">Custom</button> })}
      />,
    );
    const custom = screen.getByRole('button', { name: 'Custom' });
    custom.focus();

    rerender(
      <InlineActivityEditor
        {...props({ customToolbarItems: <button type="button">Custom</button> })}
      />,
    );

    expect(screen.getByRole('button', { name: 'Custom' })).toBe(custom);
    expect(custom).toHaveFocus();
  });
});
