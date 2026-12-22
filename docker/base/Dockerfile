FROM ubuntu:22.04 AS rcon-build
WORKDIR /build

ARG RCON_COMMIT=e7e2d9bb21930d7e2b00f9b35effe1eee1ec5585
RUN export DEBIAN_FRONTEND=noninteractive \
  && export TZ=Etc/UTC \
  && apt-get -y update \
  && apt-get install -y build-essential git cmake check pkg-config libglib2.0-dev libbsd-dev \
  && rm -rf /var/lib/apt/lists/* \
  && git init rcon \
  && git -C rcon fetch --depth 1 https://github.com/n0la/rcon.git "${RCON_COMMIT}" \
  && git -C rcon checkout --detach FETCH_HEAD \
  && mkdir rcon/build \
  && cd rcon/build \
  && cmake .. \
  && make


# The TF2 dedicated server is downloaded in a stage of its own and copied into
# the image as a layer that holds only the server files. Steam writes every file
# with the time of the download, and steamcmd changes its logs and caches next to
# them, so installing it in place gave that 1.5 GB layer a new digest in every
# build, even when Valve had changed nothing. With fixed timestamps and the app
# manifest's install time cleared, the layer stays byte-identical between builds
# until the depot content changes, and servers and registry caches that already
# hold it do not download it again. steamcmd itself (~/.local) gets the same
# treatment, without its log and metrics files, so its layer changes only when
# Valve updates steamcmd.
FROM steamcmd/steamcmd:ubuntu-22 AS tf2-download

ARG USER=tf2
ARG HOME=/home/$USER
ARG SERVER_DIR=$HOME/server
ARG APP_ID=232250
ARG TF2_SERVER_VERSION=unknown

ENV USER=$USER
ENV HOME=$HOME
ENV SERVER_DIR=$SERVER_DIR
ENV APP_ID=$APP_ID

RUN export DEBIAN_FRONTEND=noninteractive \
  && apt-get -y update \
  && apt-get install -y --no-install-recommends --no-install-suggests gettext-base \
  && rm -rf /var/lib/apt/lists/* \
  && useradd --home-dir $HOME --create-home --shell /bin/bash $USER
USER $USER
WORKDIR $HOME

COPY maps_to_keep tf2.txt.template $HOME/
COPY --chmod=775 install_tf2.sh $HOME/
RUN test -n "${TF2_SERVER_VERSION}" \
  && envsubst < $HOME/tf2.txt.template > $HOME/tf2.txt \
  && steamcmd +help +quit \
  && $HOME/install_tf2.sh \
  && find $SERVER_DIR/tf/maps -type f | grep -v "$(cat maps_to_keep)" | xargs rm -rf \
  && sed -i -E 's/^([[:space:]]*"LastUpdated"[[:space:]]+)"[0-9]+"/\1"0"/' $SERVER_DIR/steamapps/appmanifest_$APP_ID.acf \
  && grep -Eq '^[[:space:]]*"LastUpdated"[[:space:]]+"0"' $SERVER_DIR/steamapps/appmanifest_$APP_ID.acf \
  && rm -rf $HOME/.local/share/Steam/steamcmd/linux32/logs $HOME/.local/share/Steam/steamcmd/package/steam_cmd_metrics.bin \
  && find $SERVER_DIR $HOME/.local -exec touch --no-dereference --date=@0 {} +


FROM steamcmd/steamcmd:ubuntu-22

RUN export DEBIAN_FRONTEND=noninteractive \
  && export TZ=Etc/UTC \
  && dpkg --add-architecture i386 \
  && apt-get -y update \
  && apt-get install -y software-properties-common \
  && add-apt-repository multiverse \
  && apt-get -y update \
  && apt-get install -y --no-install-recommends --no-install-suggests \
  lib32gcc-s1 \
  lib32z1 \
  libncurses5:i386 \
  libbz2-1.0:i386 \
  lib32stdc++6 \
  libtinfo5:i386 \
  libcurl3-gnutls:i386 \
  wget \
  unzip \
  gettext-base \
  libbsd0 \
  && rm -rf /var/lib/apt/lists/*

ARG USER=tf2
ARG HOME=/home/$USER
ARG SERVER_DIR=$HOME/server
ARG APP_ID=232250
ARG TF2_SERVER_VERSION=unknown
ENV SRCDS_EXEC=srcds_run

ENV USER=$USER
ENV HOME=$HOME
ENV SERVER_DIR=$SERVER_DIR
ENV APP_ID=$APP_ID

# The layers of the copied server files and steamcmd also hold the entries of
# their destination directories and the parents, so these get the same fixed
# timestamp first.
RUN useradd --home-dir $HOME --create-home --shell /bin/bash $USER \
  && install -d -o $USER -g $USER $SERVER_DIR $HOME/.local \
  && touch --no-dereference --date=@0 /home $HOME $SERVER_DIR $HOME/.local
USER $USER
WORKDIR $HOME

COPY --from=tf2-download --chown=$USER:$USER $SERVER_DIR/ $SERVER_DIR/

# steamcmd, which provides the steamclient libraries srcds loads, its state
# from the download, and the install files, as they were before the split.
COPY --from=tf2-download --chown=$USER:$USER $HOME/.local/ $HOME/.local/
COPY --from=tf2-download --chown=$USER:$USER $HOME/Steam/ $HOME/Steam/
COPY --from=tf2-download --chown=$USER:$USER $HOME/tf2.txt $HOME/tf2.txt.template $HOME/install_tf2.sh $HOME/
RUN mkdir -p $HOME/.steam \
  && ln -s $HOME/.local/share/Steam/steamcmd/linux32 $HOME/.steam/sdk32

RUN ln -s $HOME/.local/share/Steam/steamcmd/linux64 $HOME/.steam/sdk64

COPY server.cfg.template ${SERVER_DIR}/tf/cfg/server.cfg.template
COPY --from=rcon-build /build/rcon/build/rcon ${SERVER_DIR}/rcon

ENV IP=0.0.0.0
ENV PORT=27015
ENV CLIENT_PORT=27016
ENV STEAM_PORT=27018
ENV STV_PORT=27020
ENV SERVER_TOKEN=""
ENV ENABLE_FAKE_IP=0

ENV RCON_PASSWORD=
ENV SERVER_HOSTNAME="A Team Fortress 2 server"
ENV SERVER_PASSWORD=
ENV STV_NAME="Source TV"
ENV STV_TITLE="A Team Fortress 2 server Source TV"
ENV STV_PASSWORD=
ENV DOWNLOAD_URL="https://fastdl.serveme.tf/"
ENV SM_ADMINS=
ENV SUMMON_START_MAP=
ENV MOTD=
ENV MOTD_URL=
ENV MOTD_TEXT=

WORKDIR $SERVER_DIR
COPY entrypoint.sh .
COPY healthcheck.sh .

ENTRYPOINT ["./entrypoint.sh"]
CMD ["+sv_pure", "1", "+map", "cp_badlands", "+maxplayers", "24"]

EXPOSE $PORT/tcp
EXPOSE $PORT/udp
EXPOSE $STV_PORT/udp

HEALTHCHECK --interval=30s --timeout=30s --start-period=20s --retries=3 CMD [ "./healthcheck.sh" ]
