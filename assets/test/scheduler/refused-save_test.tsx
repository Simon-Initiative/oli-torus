import React from 'react';
import { Provider } from 'react-redux';
import { configureStore } from '@reduxjs/toolkit';
import '@testing-library/jest-dom';
import { fireEvent, render, screen } from '@testing-library/react';
import { RefusedSaveDialog, SaveNotice } from '../../src/apps/scheduler/RefusedSaveDialog';
import {
  HierarchyItem,
  ScheduleItemType,
  initSchedulerState,
  schedulerSliceReducer,
} from '../../src/apps/scheduler/scheduler-slice';
import {
  saveAndOpenView,
  scheduleAppFlushChanges,
} from '../../src/apps/scheduler/scheduling-thunk';

// The dialog uses Bootstrap's jQuery plugin in an effect; stub it for jsdom.
beforeAll(() => {
  const jq: any = () => ({ modal: () => undefined, on: () => undefined });
  (window as any).$ = jq;
  (global as any).$ = jq;
});
afterAll(() => {
  delete (window as any).$;
  delete (global as any).$;
});

const item = (id: number, title: string, day: number): HierarchyItem => ({
  id,
  title,
  resource_id: id,
  resource_type_id: ScheduleItemType.Page,
  children: [],
  numbering_index: id,
  numbering_level: 1,
  graded: true,
  scheduling_type: 'due_by',
  manually_scheduled: true,
  removed_from_schedule: false,
  start_date: '',
  end_date: '',
  startDate: null,
  endDate: null,
  startDateTime: null,
  endDateTime: new Date(2030, 11, day, 23, 59),
});

const refused = (id: number, title: string) => ({
  id,
  title,
  start_date: null,
  end_date: new Date(2030, 11, 20, 23, 59).toISOString(),
  scheduling_type: 'due_by',
  manually_scheduled: false,
  removed_from_schedule: false,
  cut_off: ['Lopez, Ana'],
  marked_late: [],
});

const buildStore = (schedule: HierarchyItem[]) =>
  configureStore({
    reducer: { scheduler: schedulerSliceReducer },
    preloadedState: {
      scheduler: {
        ...initSchedulerState(),
        sectionSlug: 'course',
        schedule,
        dirty: schedule.map((i) => i.id),
      },
    },
    middleware: (getDefaultMiddleware) => getDefaultMiddleware({ serializableCheck: false }),
  });

const respondWith = (body: unknown) => {
  global.fetch = jest.fn().mockResolvedValue({ json: () => Promise.resolve(body) }) as any;
};

const save = async (schedule: HierarchyItem[], exams: unknown[]) => {
  respondWith({ result: 'error', error: 'shortens_in_progress', exams });
  const store = buildStore(schedule);
  await store.dispatch(scheduleAppFlushChanges() as any);

  render(
    <Provider store={store}>
      <RefusedSaveDialog />
      <SaveNotice />
    </Provider>,
  );

  return store;
};

describe('a save that would take time away from students', () => {
  beforeEach(() => {
    jest.spyOn(console, 'info').mockImplementation(() => undefined);
    jest.spyOn(console, 'error').mockImplementation(() => undefined);
  });

  it('explains what was refused and keeps every change unsaved', async () => {
    const store = await save(
      [item(1, 'Midterm 1', 13), item(2, 'Reading', 2)],
      [refused(1, 'Midterm 1')],
    );

    expect(screen.getByRole('dialog')).toHaveTextContent('Your schedule was not saved');
    expect(screen.getByText('Due date cannot change on 1 exam')).toBeInTheDocument();
    expect(screen.getByText(/Current due date: Dec 20, 11:59/)).toBeInTheDocument();
    expect(screen.getByText(/Your new date: Dec 13, 11:59/)).toBeInTheDocument();
    expect(screen.getByText('Would be cut off earlier:')).toBeInTheDocument();
    expect(screen.getByText('Lopez, Ana')).toBeInTheDocument();
    expect(screen.queryByText('Would be marked late:')).not.toBeInTheDocument();
    expect(screen.getByText(/Your other changes are still on screen/)).toBeInTheDocument();
    expect(store.getState().scheduler.dirty).toEqual([1, 2]);
    expect(store.getState().scheduler.saving).toBe(false);
  });

  it('puts back the saved dates of the refused exam only', async () => {
    const store = await save(
      [item(1, 'Midterm 1', 13), item(2, 'Reading', 2)],
      [refused(1, 'Midterm 1')],
    );

    fireEvent.click(screen.getByText('Undo all changes to this exam only'));

    const [exam, reading] = store.getState().scheduler.schedule;
    // Compared to the second: the parser does not set the milliseconds, which are never saved
    expect(Math.floor((exam.endDateTime as Date).getTime() / 1000)).toBe(
      new Date(2030, 11, 20, 23, 59).getTime() / 1000,
    );
    expect(exam.manually_scheduled).toBe(false);
    expect(reading.endDateTime?.getDate()).toBe(2);
    expect(store.getState().scheduler.dirty).toEqual([2]);
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    expect(screen.getByRole('status')).toHaveTextContent(
      'Midterm 1 is back to Dec 20. Click Save Changes to save your other changes.',
    );
    expect(global.fetch).toHaveBeenCalledTimes(1);
  });

  it('counts the exams, and says nothing about other changes when there are none', async () => {
    await save(
      [item(1, 'Midterm 1', 13), item(2, 'Midterm 2', 14)],
      [refused(1, 'Midterm 1'), refused(2, 'Midterm 2')],
    );

    expect(screen.getByText('Due date cannot change on 2 exams')).toBeInTheDocument();
    expect(screen.queryByText(/Your other changes/)).not.toBeInTheDocument();

    fireEvent.click(screen.getByText('Undo all changes to these 2 exams only'));

    expect(screen.getByRole('status')).toHaveTextContent('2 exams are back to their saved dates.');
    expect(screen.getByRole('status')).not.toHaveTextContent('Save Changes');
  });

  it('stops saving after any other failure', async () => {
    respondWith({ result: 'error' });
    const store = buildStore([item(1, 'Midterm 1', 13)]);

    await store.dispatch(scheduleAppFlushChanges() as any);

    expect(store.getState().scheduler.saving).toBe(false);
    expect(store.getState().scheduler.errorMessage).toBe('Could not save changes.');
    expect(store.getState().scheduler.dirty).toEqual([1]);
  });

  it.each([
    ['opens the view', { result: 'success', count: 1 }, false],
    ['closes the new tab', { result: 'error', error: 'shortens_in_progress', exams: [] }, true],
  ])('saving before viewing %s', async (_outcome, body, closed) => {
    respondWith(body);
    const store = buildStore([item(1, 'Midterm 1', 13)]);
    const tab = { location: { href: '' }, close: jest.fn() };
    const open = jest.spyOn(window, 'open').mockReturnValue(tab as any);

    const done = saveAndOpenView(store.dispatch as any, 'http://localhost/view');
    // Opened during the click, or the browser would block it once the save returns
    expect(open).toHaveBeenCalledWith('', '_blank');
    await done;

    expect(tab.location.href).toBe(closed ? '' : 'http://localhost/view');
    expect(tab.close).toHaveBeenCalledTimes(closed ? 1 : 0);
  });
});
