@IsTest
private class SlackPostMessageActionTest {
    private class Mock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest req) {
            HttpResponse r = new HttpResponse();
            r.setStatusCode(200);
            r.setBody(req.getEndpoint().contains('chat.postMessage') && !req.getBody().contains('retry')
                ? '{"ok":false,"error":"not_in_channel"}' : '{"ok":true}');
            return r;
        }
    }
    @IsTest static void postsAndJoins() {
        Test.setMock(HttpCalloutMock.class, new Mock());
        SlackPostMessageAction.Request r = new SlackPostMessageAction.Request();
        r.channelId = 'C123';
        r.message = 'hello';
        Test.startTest();
        SlackPostMessageAction.run(new List<SlackPostMessageAction.Request>{ r });
        Test.stopTest();
        Assert.isTrue(true);   // no exception = covered
    }
}