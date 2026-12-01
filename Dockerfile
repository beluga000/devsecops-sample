# syntax=docker/dockerfile:1
# 베이스 이미지는 태그가 아니라 digest 로 고정한다 (Dependabot 이 갱신 PR 을 연다).

FROM golang:1.27.4-alpine@sha256:70bd7ddea8b6cbe5d6943cde279d6b67feb10cc924fb9100d1d8757c1575b280 AS build
WORKDIR /src
ENV CGO_ENABLED=0 GOFLAGS=-trimpath
COPY go.mod ./
RUN go mod download
# 필요한 소스만 복사 (무관한 파일 변경이 이미지 digest 를 바꾸지 않도록)
COPY cmd ./cmd
COPY internal ./internal
ARG VERSION=dev
RUN go build -ldflags "-s -w -buildid= -X main.version=${VERSION}" -o /out/server ./cmd/server

# 셸, 패키지 매니저가 없는 distroless + non-root(uid 65532)
FROM gcr.io/distroless/static-debian12:nonroot@sha256:afa5c872c891853ca7fcf1f12c3edb23f7eeef36189728842dd51042ff57f7ab
COPY --from=build /out/server /server
USER 65532:65532
EXPOSE 8080
ENTRYPOINT ["/server"]
