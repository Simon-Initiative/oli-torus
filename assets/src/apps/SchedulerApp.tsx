import React from 'react';
import { Provider } from 'react-redux';
import { globalStore } from 'state/store';
import { configureStore } from '../state/store';
import { registerApplication } from './app';
import { ScheduleEditor } from './scheduler/ScheduleEditor';
import { initState, schedulerAppReducer } from './scheduler/scheduler-reducer';
import { StringDate } from './scheduler/scheduler-slice';

export interface SchedulerAppProps {
  start_date: StringDate;
  end_date: StringDate;
  title: string;
  section_slug: string;
  display_curriculum_item_numbering: boolean;
  edit_section_details_url: string;
  is_blueprint: boolean;
  preferred_scheduling_time: string;
  timezone_abbreviation: string;
  agenda: boolean;
}

const store = configureStore(initState(), schedulerAppReducer, { name: 'SchedulerApp' });

const ScheduleEditorApp: React.FC<SchedulerAppProps> = React.memo(
  ({
    start_date,
    end_date,
    title,
    section_slug,
    display_curriculum_item_numbering,
    edit_section_details_url,
    is_blueprint,
    preferred_scheduling_time,
    timezone_abbreviation,
    agenda,
  }) => (
    <Provider store={store}>
      <ScheduleEditor
        start_date={start_date}
        end_date={end_date}
        title={title}
        section_slug={section_slug}
        display_curriculum_item_numbering={display_curriculum_item_numbering}
        wizard_mode={false} // TODO - set this from torus
        edit_section_details_url={edit_section_details_url}
        is_blueprint={is_blueprint}
        preferred_scheduling_time={preferred_scheduling_time}
        timezone_abbreviation={timezone_abbreviation}
        agenda={agenda}
      />
    </Provider>
  ),
);

ScheduleEditorApp.displayName = 'ScheduleEditorApp';

registerApplication('ScheduleEditor', ScheduleEditorApp, globalStore);
