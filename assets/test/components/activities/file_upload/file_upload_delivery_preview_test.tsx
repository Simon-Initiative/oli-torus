import React from 'react';
import { Provider } from 'react-redux';
import '@testing-library/jest-dom';
import { render, screen } from '@testing-library/react';
import { DeliveryMode } from 'components/activities/DeliveryElement';
import { DeliveryElementProvider } from 'components/activities/DeliveryElementProvider';
import { FileUploadComponent } from 'components/activities/file_upload/FileUploadDelivery';
import { defaultModel } from 'components/activities/file_upload/utils';
import { activityDeliverySlice } from 'data/activities/DeliveryState';
import { defaultActivityState } from 'data/activities/utils';
import { configureStore } from 'state/store';
import { defaultDeliveryElementProps } from '../../../utils/activity_mocks';

const renderFileUpload = (mode: DeliveryMode) => {
  const model = defaultModel();
  const store = configureStore({}, activityDeliverySlice.reducer);

  return render(
    <Provider store={store}>
      <DeliveryElementProvider
        {...defaultDeliveryElementProps}
        model={model}
        state={defaultActivityState(model)}
        context={{
          batchScoring: true,
          oneAtATime: false,
          ordinal: 1,
          maxAttempts: 1,
          scoringStrategyId: 1,
          graded: false,
          surveyId: null,
          groupId: null,
          userId: 0,
          pageAttemptGuid: '',
          sectionSlug: '',
          projectSlug: '',
          bibParams: [],
          showFeedback: true,
          renderPointMarkers: false,
          isAnnotationLevel: false,
          variables: {},
          pageLinkParams: {},
          allowHints: false,
        }}
        mode={mode}
        preview={mode === 'author_preview'}
      >
        <FileUploadComponent />
      </DeliveryElementProvider>
    </Provider>,
  );
};

describe('file upload delivery preview limitation', () => {
  it('explains the limitation in author page preview', async () => {
    renderFileUpload('author_preview');

    expect(
      await screen.findByRole('button', { name: 'Preview limitation: File upload' }),
    ).toBeInTheDocument();
    expect(screen.getByRole('tooltip', { hidden: true })).toHaveTextContent(
      'File uploads are not available in page preview.',
    );
  });

  it('does not show the limitation in student delivery', async () => {
    renderFileUpload('delivery');

    expect(await screen.findByText('Your Submission')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /Preview limitation/ })).not.toBeInTheDocument();
  });
});
