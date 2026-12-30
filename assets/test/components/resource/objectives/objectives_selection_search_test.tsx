import React from 'react';
import { fireEvent, render, screen } from '@testing-library/react';
import { ObjectivesSelection } from 'components/resource/objectives/ObjectivesSelection';
import { Objective } from 'data/content/objective';

const objectives: Objective[] = [
  { id: 1, title: 'Parent', parentIds: null },
  { id: 2, title: 'Child', parentIds: [1] },
];

const renderSearchOnlySelector = (selected: number[] = []) =>
  render(
    <ObjectivesSelection
      objectives={objectives}
      selected={selected}
      editMode={true}
      projectSlug="project"
      attachmentType="activity"
      loWellFormed={true}
      onEdit={jest.fn()}
      onRegisterNewObjective={jest.fn()}
    />,
  );

const renderEmptyPageSelector = () =>
  render(
    <ObjectivesSelection
      objectives={[]}
      selected={[]}
      editMode={true}
      projectSlug="project"
      attachmentType="page"
      loWellFormed={true}
      onEdit={jest.fn()}
      onRegisterNewObjective={jest.fn()}
    />,
  );

it('selects a sub-objective alongside a parent in the well-formed page picker', () => {
  const onEdit = jest.fn();
  render(
    <ObjectivesSelection
      objectives={objectives}
      selected={[1]}
      editMode={true}
      projectSlug="project"
      attachmentType="page"
      loWellFormed={true}
      onEdit={onEdit}
    />,
  );

  const input = screen.getByRole('textbox');
  fireEvent.focus(input);
  fireEvent.change(input, { target: { value: 'Child' } });
  fireEvent.click(screen.getByRole('option', { name: 'Child' }));

  expect(onEdit).toHaveBeenCalledWith([1, 2]);
});

describe('well-formed activity objective search', () => {
  it('uses the page descriptor when no objectives are available', () => {
    renderEmptyPageSelector();

    expect(screen.getByRole('textbox')).toHaveAttribute(
      'placeholder',
      'Select or create learning objectives...',
    );
  });

  it('identifies the input as search and explains when no eligible objective matches', () => {
    renderSearchOnlySelector();

    const input = screen.getByRole('textbox');
    expect(input).toHaveAttribute('placeholder', 'Select sub-objectives...');

    fireEvent.change(input, { target: { value: 'No matching objective' } });

    expect(screen.getByText('No eligible learning objectives found.')).toBeInTheDocument();
  });

  it('clears unmatched search text on blur', () => {
    renderSearchOnlySelector([2]);

    const input = screen.getByRole('textbox');
    fireEvent.change(input, { target: { value: 'Unsaved search' } });
    fireEvent.blur(input);

    expect(screen.getByRole('textbox')).toHaveValue('');
    expect(screen.getByText('Child')).toBeInTheDocument();
  });
});
