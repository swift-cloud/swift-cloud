import Foundation

extension AWS {
    /// An AppSync Event API: serverless pub/sub over WebSocket. Clients subscribe to channels such as
    /// `/<namespace>/<segment>`, and publishers post events over HTTP (`httpURL`) or WebSocket (`realtimeURL`).
    public struct EventAPI: AWSComponent {
        public let api: Resource
        public let namespaces: [Resource]

        public var name: Output<String> {
            api.name
        }

        public var id: Output<String> {
            api.output.keyPath("apiId")
        }

        public var arn: Output<String> {
            api.output.keyPath("apiArn")
        }

        /// The host HTTP publishing goes to, and the `host` a WebSocket's authorization header names.
        public var httpHostname: Output<String> {
            api.output.keyPath("dns", "HTTP")
        }

        public var realtimeHostname: Output<String> {
            api.output.keyPath("dns", "REALTIME")
        }

        public var httpURL: Output<String> {
            "https://\(httpHostname)/event"
        }

        public var realtimeURL: Output<String> {
            "wss://\(realtimeHostname)/event/realtime"
        }

        /// `connect`, `publish` and `subscribe` are the API's defaults; a namespace can override the last two.
        public init(
            _ name: String,
            namespaces: [Namespace] = [.init("default")],
            connect: [AuthMode] = [.iam],
            publish: [AuthMode] = [.iam],
            subscribe: [AuthMode] = [.iam],
            options: Resource.Options? = nil,
            context: Context = .current
        ) {
            let allModes = connect + publish + subscribe + namespaces.flatMap { ($0.publish ?? []) + ($0.subscribe ?? []) }
            var providers: [AuthMode] = []
            for mode in allModes where !providers.contains(where: { $0.providerKey == mode.providerKey }) {
                providers.append(mode)
            }

            api = Resource(
                name: name,
                type: "aws:appsync:Api",
                properties: [
                    // Event API names allow up to 50 characters.
                    "name": tokenize(context.stage, name, maxLength: 50),
                    "eventConfig": [
                        "authProviders": providers.map(\.provider),
                        "connectionAuthModes": connect.map(\.authMode),
                        "defaultPublishAuthModes": publish.map(\.authMode),
                        "defaultSubscribeAuthModes": subscribe.map(\.authMode),
                    ],
                ],
                options: options,
                context: context
            )

            let apiId = api.output.keyPath("apiId")
            self.namespaces = namespaces.map { namespace in
                Resource(
                    name: "\(name)-\(namespace.name)",
                    type: "aws:appsync:ChannelNamespace",
                    properties: [
                        "apiId": apiId,
                        "name": namespace.name,
                        "publishAuthModes": namespace.publish?.map(\.authMode),
                        "subscribeAuthModes": namespace.subscribe?.map(\.authMode),
                        // Pulumi YAML interpolates `${...}`; `$${` keeps JS template literals intact.
                        "codeHandlers": namespace.code?.replacingOccurrences(of: "${", with: "$${"),
                    ],
                    options: options,
                    context: context
                )
            }

            for case .lambda(let function, _, _) in providers {
                function.grantInvokePermission(
                    name: api.chosenName,
                    arn: api.output.keyPath("apiArn"),
                    principal: "appsync.amazonaws.com"
                )
            }
        }
    }
}

extension AWS.EventAPI: Linkable {
    public var actions: [String] {
        [
            "appsync:EventConnect",
            "appsync:EventPublish",
            "appsync:EventSubscribe",
        ]
    }

    public var resources: [Output<String>] {
        [arn, "\(arn)/*"]
    }

    public var properties: LinkProperties? {
        return .init(
            type: "eventapi",
            name: api.chosenName,
            properties: [
                "id": id,
                "httpHostname": httpHostname,
                "realtimeHostname": realtimeHostname,
                "httpURL": httpURL,
                "realtimeURL": realtimeURL,
            ]
        )
    }
}

extension AWS.EventAPI {
    public struct Namespace {
        public let name: String
        public let publish: [AuthMode]?
        public let subscribe: [AuthMode]?
        public let code: String?

        /// `publish` and `subscribe` override the API's defaults when set. `code` is an `APPSYNC_JS` module
        /// exporting `onPublish` and/or `onSubscribe`.
        public init(
            _ name: String,
            publish: [AuthMode]? = nil,
            subscribe: [AuthMode]? = nil,
            code: String? = nil
        ) {
            self.name = name
            self.publish = publish
            self.subscribe = subscribe
            self.code = code
        }
    }

    public enum AuthMode {
        /// SigV4-signed requests; link the API to a function to let it connect, publish and subscribe.
        case iam
        /// A function that receives the client's `Authorization` value and answers `isAuthorized`.
        /// AppSync caches its answer per token, operation and channel for `resultTTL`.
        case lambda(
            AWS.Function,
            resultTTL: Duration = .seconds(300),
            identityValidationExpression: String? = nil
        )
        case cognito(
            userPoolId: String,
            region: String,
            appIdClientRegex: String? = nil
        )
        case openIDConnect(
            issuer: String,
            clientId: String? = nil,
            authTTL: Duration? = nil,
            issuedAtTTL: Duration? = nil
        )

        var authType: String {
            switch self {
            case .iam: "AWS_IAM"
            case .lambda: "AWS_LAMBDA"
            case .cognito: "AMAZON_COGNITO_USER_POOLS"
            case .openIDConnect: "OPENID_CONNECT"
            }
        }

        var authMode: AnyEncodable {
            ["authType": authType]
        }

        var providerKey: String {
            switch self {
            case .iam: authType
            case .lambda(let function, _, _): "\(authType):\(function.function.chosenName)"
            case .cognito(let userPoolId, _, _): "\(authType):\(userPoolId)"
            case .openIDConnect(let issuer, _, _, _): "\(authType):\(issuer)"
            }
        }

        var provider: AnyEncodable {
            switch self {
            case .iam:
                return ["authType": authType]
            case .lambda(let function, let resultTTL, let identityValidationExpression):
                return [
                    "authType": authType,
                    "lambdaAuthorizerConfig": [
                        "authorizerUri": function.function.arn,
                        "authorizerResultTtlInSeconds": resultTTL.components.seconds,
                        "identityValidationExpression": identityValidationExpression,
                    ],
                ]
            case .cognito(let userPoolId, let region, let appIdClientRegex):
                return [
                    "authType": authType,
                    "cognitoConfig": [
                        "userPoolId": userPoolId,
                        "awsRegion": region,
                        "appIdClientRegex": appIdClientRegex,
                    ],
                ]
            case .openIDConnect(let issuer, let clientId, let authTTL, let issuedAtTTL):
                // AppSync reads both TTLs in milliseconds.
                return [
                    "authType": authType,
                    "openidConnectConfig": [
                        "issuer": issuer,
                        "clientId": clientId,
                        "authTtl": authTTL.map { $0.components.seconds * 1000 },
                        "iatTtl": issuedAtTTL.map { $0.components.seconds * 1000 },
                    ],
                ]
            }
        }
    }
}
