import Foundation
import Testing

@testable import CloudAWS
@testable import CloudCore

@Suite("Event API Tests")
struct EventAPITests {
    struct TestProject: Project {
        func build() async throws -> CloudCore.Outputs {
            return [:]
        }
    }

    func makeContext() -> Context {
        Context(
            stage: "testing",
            project: TestProject(),
            package: .init(name: "test"),
            store: .init(),
            builder: .init()
        )
    }

    func properties(of type: String, in context: Context) throws -> [[String: Any]] {
        try context.store.resources.filter { $0.type == type }.map { resource in
            let data = try JSONEncoder().encode(resource.properties)
            return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
    }

    @Test("Defaults to IAM everywhere and a default namespace")
    func defaults() throws {
        let context = makeContext()
        let api = Context.$current.withValue(context) {
            AWS.EventAPI("events", context: context)
        }

        let apiProperties = try #require(try properties(of: "aws:appsync:Api", in: context).first)
        #expect(apiProperties["name"] as? String == "testing-events")
        let eventConfig = try #require(apiProperties["eventConfig"] as? [String: Any])
        #expect(eventConfig["authProviders"] as? [[String: String]] == [["authType": "AWS_IAM"]])
        #expect(eventConfig["connectionAuthModes"] as? [[String: String]] == [["authType": "AWS_IAM"]])

        let namespaces = try properties(of: "aws:appsync:ChannelNamespace", in: context)
        #expect(namespaces.count == 1)
        #expect(namespaces.first?["name"] as? String == "default")
        #expect(namespaces.first?["apiId"] as? String == "${testing-events.apiId}")

        #expect(api.httpURL.description == "https://${testing-events.dns.HTTP}/event")
        #expect(api.realtimeURL.description == "wss://${testing-events.dns.REALTIME}/event/realtime")
    }

    @Test("A Lambda authorizer becomes one provider and may invoke its function")
    func lambdaAuthorizer() throws {
        let context = makeContext()
        Context.$current.withValue(context) {
            let authorizer = AWS.Function("authorizer", targetName: "Authorizer", context: context)
            _ = AWS.EventAPI(
                "chat",
                namespaces: [
                    .init("rooms", subscribe: [.lambda(authorizer)], code: "export const x = `${a}`")
                ],
                connect: [.lambda(authorizer, resultTTL: .seconds(60))],
                publish: [.iam],
                subscribe: [.lambda(authorizer)],
                context: context
            )
        }

        let apiProperties = try #require(try properties(of: "aws:appsync:Api", in: context).first)
        let eventConfig = try #require(apiProperties["eventConfig"] as? [String: Any])
        let providers = try #require(eventConfig["authProviders"] as? [[String: Any]])
        #expect(providers.map { $0["authType"] as? String } == ["AWS_LAMBDA", "AWS_IAM"])
        let lambdaConfig = try #require(providers.first?["lambdaAuthorizerConfig"] as? [String: Any])
        #expect(lambdaConfig["authorizerUri"] as? String == "${testing-authorizer.arn}")
        #expect(lambdaConfig["authorizerResultTtlInSeconds"] as? Int == 60)
        #expect(eventConfig["defaultPublishAuthModes"] as? [[String: String]] == [["authType": "AWS_IAM"]])
        #expect(eventConfig["defaultSubscribeAuthModes"] as? [[String: String]] == [["authType": "AWS_LAMBDA"]])

        let namespace = try #require(try properties(of: "aws:appsync:ChannelNamespace", in: context).first)
        #expect(namespace["subscribeAuthModes"] as? [[String: String]] == [["authType": "AWS_LAMBDA"]])
        #expect(namespace["codeHandlers"] as? String == "export const x = `$${a}`")

        let permissions = try properties(of: "aws:lambda:Permission", in: context)
        #expect(permissions.count == 1)
        #expect(permissions.first?["principal"] as? String == "appsync.amazonaws.com")
        #expect(permissions.first?["sourceArn"] as? String == "${testing-chat.apiArn}")
    }

    @Test("Linking grants the event actions on the API and its namespaces")
    func linking() throws {
        let context = makeContext()
        let api = Context.$current.withValue(context) {
            AWS.EventAPI("events", context: context)
        }

        #expect(api.actions == ["appsync:EventConnect", "appsync:EventPublish", "appsync:EventSubscribe"])
        #expect(api.resources.map(\.description) == ["${testing-events.apiArn}", "${testing-events.apiArn}/*"])
        let keys = try #require(api.properties?.properties.keys).sorted()
        #expect(keys == ["httpHostname", "httpURL", "id", "realtimeHostname", "realtimeURL"])
    }
}
