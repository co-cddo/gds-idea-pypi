// Rewrites directory-style requests ("/", "/simple/", "/simple/<pkg>/") to
// their index.html before CloudFront reaches the origin. Any other path
// (e.g. "/simple/hatchling/" for a package we don't host) falls straight
// through to S3 and gets a real 404 - see the AllowCloudFrontListBucket
// statement in s3.tf.
function handler(event) {
    var request = event.request;
    if (request.uri.endsWith('/')) {
        request.uri += 'index.html';
    }
    return request;
}
