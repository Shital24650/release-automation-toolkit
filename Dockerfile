# Build the console application with the full .NET SDK.
FROM mcr.microsoft.com/dotnet/sdk:8.0 AS build
WORKDIR /src
COPY dotnet/ReleaseCheck/ReleaseCheck.csproj dotnet/ReleaseCheck/
RUN dotnet restore dotnet/ReleaseCheck/ReleaseCheck.csproj
COPY dotnet/ReleaseCheck/ dotnet/ReleaseCheck/
RUN dotnet publish dotnet/ReleaseCheck/ReleaseCheck.csproj -c Release -o /app/publish --no-restore

# The smaller runtime image only contains what is needed to run the tool.
FROM mcr.microsoft.com/dotnet/runtime:8.0 AS runtime
WORKDIR /app
COPY --from=build /app/publish .
COPY services.json .
ENTRYPOINT ["dotnet", "ReleaseCheck.dll"]
