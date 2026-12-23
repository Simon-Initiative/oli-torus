import { createAsyncThunk } from '@reduxjs/toolkit';
import uniq from 'lodash/uniq';
import { dateTimeInTorusFormat, dateWithoutTimeLabel } from './date-utils';
import { SchedulerAppState } from './scheduler-reducer';
import { StringDate, getScheduleItem } from './scheduler-slice';
import {
  ScheduleUpdate,
  clearSchedule,
  loadSchedule,
  updateAgenda,
  updateSchedule,
} from './scheduling-service';

interface StartupPayload {
  start_date: StringDate;
  end_date: StringDate;
  title: string;
  section_slug: string;
  display_curriculum_item_numbering: boolean;
  preferred_scheduling_time: string;
  agenda: boolean;
}

interface ClearPayload {
  section_slug: string;
}

export const clearSectionSchedule = createAsyncThunk(
  'schedule/clear',
  async (param: ClearPayload, thunkAPI) => {
    return clearSchedule(param.section_slug);
  },
);

export const updateSectionAgenda = createAsyncThunk(
  'schedule/updateAgenda',
  async (params: { section_slug: string; agenda: boolean }, thunkAPI) => {
    return updateAgenda(params.section_slug, params.agenda);
  },
);

export const scheduleAppFlushChanges = createAsyncThunk(
  'schedule/flushChanges',
  async (param, thunkAPI) => {
    const state = thunkAPI.getState() as SchedulerAppState;
    const dirty = uniq(state.scheduler.dirty);
    const schedule = state.scheduler.schedule;

    if (dirty.length === 0) return;

    const updates: ScheduleUpdate[] = dirty
      .map((id) => {
        const item = getScheduleItem(id, schedule);
        if (!item) return null;
        return {
          start_date: item.graded
            ? dateTimeInTorusFormat(item.startDateTime)
            : dateWithoutTimeLabel(item.startDate),
          end_date:
            item.scheduling_type === 'due_by'
              ? dateTimeInTorusFormat(item.endDateTime) // For due-by we need the time as well as the date.
              : dateWithoutTimeLabel(item.endDate),
          id: item.id,
          scheduling_type: item.scheduling_type,
          manually_scheduled: item.manually_scheduled,
          removed_from_schedule: item.removed_from_schedule,
        };
      })
      .filter((i) => !!i) as ScheduleUpdate[];
    console.info(
      'Saving: ',
      dirty
        .map((id) => getScheduleItem(id, schedule))
        .map((i) => `${i?.title} ${i?.numbering_index ?? ''}`)
        .join(', '),
    );
    try {
      const response = await updateSchedule(state.scheduler.sectionSlug, updates);
      if (response.refused) {
        window.dispatchEvent(new Event('schedule-update-failed'));
        return thunkAPI.rejectWithValue(response.refused);
      }
      window.dispatchEvent(new Event('schedule-updated'));
    } catch (e) {
      console.error(e);
      window.dispatchEvent(new Event('schedule-update-failed'));
      throw e;
    }
  },
);

/** Saves and then shows `url` in a new tab, which is closed again if nothing was saved. */
export const saveAndOpenView = async (dispatch: (action: any) => any, url: string) => {
  // Opened during the click: browsers block a tab opened after waiting for the save
  const tab = window.open('', '_blank');
  const result = await dispatch(scheduleAppFlushChanges());

  if (!tab) return;
  if (scheduleAppFlushChanges.fulfilled.match(result)) {
    tab.location.href = url;
  } else {
    tab.close();
  }
};

export const scheduleAppStartup = createAsyncThunk(
  'schedule/startup',
  async (
    {
      start_date,
      end_date,
      title,
      section_slug,
      display_curriculum_item_numbering,
      preferred_scheduling_time,
      agenda,
    }: StartupPayload,
    // eslint-disable-next-line @typescript-eslint/no-unused-vars
    thunkAPI,
  ) => {
    const response = await loadSchedule(section_slug);
    return {
      schedule: response,
      preferred_scheduling_time,
      start_date,
      end_date,
      title,
      display_curriculum_item_numbering,
      section_slug,
      agenda,
    };
  },
);
