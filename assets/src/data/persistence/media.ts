import { ProjectSlug } from 'data/types';
import { MediaItem, PaginatedResponse } from 'types/media';
import { ServerError, makeRequest } from './common';
import { getBaseURL } from './config';

const fetch = (window as any).fetch;

export type MediaItemCreated = {
  title: 'success';
  url: string;
};

export type MediaItemsDeleted = {
  type: 'success';
  count: number;
};

export type SuperActivityMediaVerification = {
  statuses: Record<string, 'verified' | 'missing'>;
};

export type SuperActivityPackageImport = {
  type: 'success';
  model: any;
};

export type SuperActivityBundleRepair = {
  type: 'success';
  model: any;
};

export type SuperActivityPackageImportError = ServerError & {
  code?: string;
  details?: Record<string, any>;
};

export type SuperActivityPackageExport = {
  blob: Blob;
  filename: string;
};

export function getFileName(file: File) {
  const fileNameWithDot = file.name.slice(
    0,
    file.name.indexOf('.') !== -1 ? file.name.indexOf('.') + 1 : file.name.length,
  );
  const extension =
    file.name.indexOf('.') !== -1 ? file.name.substr(file.name.indexOf('.') + 1).toLowerCase() : '';

  return fileNameWithDot + extension;
}

export function encodeFile(file: File): Promise<string> {
  const reader = new FileReader();

  if (file) {
    return new Promise((resolve, reject) => {
      reader.addEventListener(
        'load',
        () => {
          if (reader.result === '') {
            // Max string-size in V8 is 512mb, if your base64 string is bigger than that,
            // file-reader will return an empty string here
            reject('failed to encode');
          } else if (reader.result !== null) {
            resolve((reader.result as string).substr((reader.result as string).indexOf(',') + 1));
          } else {
            reject('failed to encode');
          }
        },
        false,
      );

      reader.readAsDataURL(file);
    });
  }
  return Promise.reject('file was null');
}

export function createMedia(
  project: ProjectSlug,
  file: File,
): Promise<MediaItemCreated | ServerError> {
  const fileName = getFileName(file);
  return encodeFile(file).then((encoding: string) => {
    const body = {
      file: encoding,
      name: fileName,
    };
    const params = {
      method: 'POST',
      body: JSON.stringify(body),
      url: `/media/project/${project}`,
    };

    return makeRequest<MediaItemCreated>(params);
  });
}

export function createSuperActivityMedia(
  directory: string,
  file: File,
): Promise<MediaItemCreated | ServerError> {
  const fileName = getFileName(file);
  return encodeFile(file).then((encoding: string) => {
    const body = {
      file: encoding,
      name: fileName,
      directory: directory,
    };
    const params = {
      method: 'POST',
      body: JSON.stringify(body),
      url: '/superactivity/media',
    };

    return makeRequest<MediaItemCreated>(params);
  });
}

export function verifySuperActivityMedia(
  projectSlug: string,
  activityId: number,
  references: string[],
): Promise<SuperActivityMediaVerification | ServerError> {
  const params = {
    method: 'POST',
    body: JSON.stringify({
      projectSlug,
      activityId,
      references,
    }),
    url: '/superactivity/media/verify',
  };

  return makeRequest<SuperActivityMediaVerification>(params);
}

export function exportSuperActivityPackage(
  projectSlug: string,
  activityId: number,
  model: object,
): Promise<SuperActivityPackageExport | ServerError> {
  return new Promise((resolve, reject) => {
    return fetch(getBaseURL() + '/superactivity/package/export', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ projectSlug, activityId, model }),
    })
      .then((response: Response) => {
        if (!response.ok) {
          response.text().then((text) => {
            let message;
            try {
              message = JSON.parse(text);
              if (message.message !== undefined) {
                message = message.message;
              }
            } catch (e) {
              message = text;
            }

            reject({
              status: response.status,
              statusText: response.statusText,
              message,
            });
          });
        } else {
          const disposition = response.headers.get('content-disposition') || '';
          const match = disposition.match(/filename="([^"]+)"/);
          const filename = match?.[1] || 'embedded_activity_package.zip';

          response.blob().then((blob) => resolve({ blob, filename }));
        }
      })
      .catch((error: { status: string; statusText: string; message: string }) =>
        reject({
          status: error.status,
          statusText: error.statusText,
          message: error.message,
        }),
      );
  });
}

export function importSuperActivityPackage(
  file: File,
  projectSlug: string,
  activityId: number,
): Promise<SuperActivityPackageImport | ServerError> {
  const body = new FormData();
  body.append('upload', file, file.name);
  body.append('projectSlug', projectSlug);
  body.append('activityId', String(activityId));

  return new Promise((resolve, reject) => {
    return fetch(getBaseURL() + '/superactivity/package/import', {
      method: 'POST',
      headers: {},
      body,
    })
      .then((response: Response) => {
        if (!response.ok) {
          response.text().then((text) => {
            let payload: any = null;

            try {
              payload = JSON.parse(text);
            } catch (_e) {
              payload = null;
            }

            reject({
              type: 'ServerError',
              result: 'failure',
              status: String(response.status),
              statusText: response.statusText,
              message: payload?.message || text,
              code: payload?.code,
              details: payload?.details,
            } as SuperActivityPackageImportError);
          });
        } else {
          response.json().then((json) => resolve(json));
        }
      })
      .catch((error: { status: string; statusText: string; message: string }) =>
        reject({
          type: 'ServerError',
          result: 'failure',
          status: error.status,
          statusText: error.statusText,
          message: error.message,
        } as SuperActivityPackageImportError),
      );
  });
}

export function repairSuperActivityBundle(
  projectSlug: string,
  activityId: number,
  model: object,
): Promise<SuperActivityBundleRepair | ServerError> {
  const params = {
    method: 'POST',
    body: JSON.stringify({
      projectSlug,
      activityId,
      model,
    }),
    url: '/superactivity/package/repair',
  };

  return makeRequest<SuperActivityBundleRepair>(params);
}

export function deleteMedia(
  project: ProjectSlug,
  mediaIds: string[],
): Promise<MediaItemsDeleted | ServerError> {
  const params = {
    method: 'POST',
    url: `/media/project/${project}/delete`,
    body: JSON.stringify({ mediaItemIds: mediaIds }),
  };

  return makeRequest<MediaItemsDeleted>(params);
}

export function fetchMedia(
  project: ProjectSlug,
  offset?: number,
  limit?: number,
  mimeFilter?: string[],
  urlFilter?: string,
  searchText?: string,
  orderBy?: string,
  order?: string,
): Promise<PaginatedResponse<MediaItem> | ServerError> {
  const query = Object.assign(
    {},
    offset ? { offset } : {},
    limit ? { limit } : {},
    mimeFilter ? { mimeFilter } : {},
    urlFilter ? { urlFilter } : {},
    searchText ? { searchText } : {},
    orderBy ? { orderBy } : {},
    order ? { order } : {},
  );

  const params = {
    method: 'GET',
    query,
    url: `/media/project/${project}`,
  };

  return makeRequest<PaginatedResponse<MediaItem>>(params);
}

export interface MediaCurriculumContainer {
  id: number;
  level: number;
  label: string;
}

/** Fetches the draft hierarchy options displayed by the authoring media picker. */
export async function fetchMediaCurriculum(project: ProjectSlug) {
  const response = await makeRequest<{ containers: MediaCurriculumContainer[] }>({
    url: `/media/project/${project}/curriculum`,
  });
  if ('containers' in response) return response.containers;
  throw new Error(response.message);
}

/** Fetches all library items used in the selected container's saved draft pages. */
export async function fetchMediaCurriculumItems(project: ProjectSlug, containerId: number) {
  const response = await makeRequest<{ items: MediaItem[] }>({
    url: `/media/project/${project}/curriculum/${containerId}`,
  });
  if ('items' in response) return response.items;
  throw new Error(response.message);
}
