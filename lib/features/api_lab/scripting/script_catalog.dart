/// Catalogue of the Postman APIs this runtime deliberately does not provide, shared by the runtime
/// (which installs a stopping placeholder for each) and the static analyzer (which flags them).
library;

/// `pm.*` member paths that stop the script with `ScriptOutcome.unsupported`.
const List<String> unsupportedPmPaths = [
  'pm.sendRequest',
  'pm.execution.setNextRequest',
  'pm.execution.runRequest',
  'pm.execution.skipRequest',
  'pm.vault',
  'pm.cookies.jar',
  'pm.require',
  'pm.visualizer',
  'pm.test.skip',
  'pm.iterationData.set',
  'pm.iterationData.unset',
  'pm.iterationData.clear',
  'pm.request.headers.add',
  'pm.request.headers.upsert',
  'pm.request.headers.remove',
  'pm.request.headers.clear',
  'pm.request.headers.append',
  'pm.request.addHeader',
  'pm.request.removeHeader',
  'pm.request.upsertHeader',
  'pm.request.auth',
  'pm.request.url.update',
  'pm.request.url.addQueryParams',
  'pm.request.url.removeQueryParams',
  'pm.request.body.update',
  'pm.response.headers.add',
  'pm.response.headers.upsert',
  'pm.response.headers.remove',
];

/// Chai words accepted after `pm.expect(…)`.
const Set<String> chaiLanguageChains = {
  'to', 'be', 'been', 'is', 'that', 'which', 'and', 'has', 'have', 'with', 'at', 'of', 'same', 'but', 'does', //
  'still', 'also',
};

const Set<String> chaiAssertionWords = {
  'not', 'deep', 'any', 'all', 'own', 'include', 'includes', 'contain', 'contains', 'length', 'lengthOf', 'a', 'an', //
  'ok', 'true', 'false', 'null', 'undefined', 'NaN', 'exist', 'empty', 'equal', 'equals', 'eq', 'eql', 'eqls',
  'above', 'gt', 'greaterThan', 'below', 'lt', 'lessThan', 'least', 'gte', 'most', 'lte', 'within', 'oneOf',
  'match', 'matches', 'keys', 'key', 'members', 'property', 'nested', 'ownProperty', 'haveOwnProperty', 'instanceOf',
  'instanceof', 'closeTo', 'approximately', 'satisfy', 'satisfies', 'string', 'throw', 'throws', 'Throw', 'finite',
};

/// Extra words accepted when the assertion target is `pm.response`.
const Set<String> chaiResponseWords = {
  'status', 'header', 'json', 'body', 'jsonBody', 'withBody', 'success', 'info', 'redirection', 'clientError', //
  'serverError', 'error', 'accepted', 'badRequest', 'unauthorized', 'forbidden', 'notFound', 'notAcceptable',
  'rateLimited',
};
